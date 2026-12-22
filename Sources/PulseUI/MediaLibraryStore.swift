import Foundation
import AppKit
import Observation
import PulseCore

/// The live media library: items, search, selection and its own autosaved file.
/// Scanning, file checks, encoding and decoding all run off the main actor.
@MainActor @Observable public final class MediaLibrary {
    public private(set) var data = LibraryData()
    /// Items whose file could not be found at the last check.
    public private(set) var missing: Set<UUID> = []
    /// Items that match `filter`, in library order.
    public private(set) var visible: [MediaItem] = []
    public private(set) var allTags: [String] = []
    public var filter = LibraryFilter() { didSet { if filter != oldValue { refilter() } } }
    public var selection: Set<UUID> = []
    /// Files found so far while folders are being scanned (nil = not scanning).
    public private(set) var scanCount: Int?
    /// Short result of the last action, shown in the panel.
    public var notice: String?

    @ObservationIgnored private var url: URL?
    @ObservationIgnored private var loading: Task<Void, Never>?
    @ObservationIgnored private var scan: Task<Void, Never>?
    @ObservationIgnored private var scanSerial = 0
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored private var needsSave = false
    @ObservationIgnored private let saveQueue = DispatchQueue(label: "PulseUI.library.save", qos: .utility)

    public init() {}

    public var items: [MediaItem] { data.items }
    public func item(_ id: UUID) -> MediaItem? { data.items.first { $0.id == id } }

    // MARK: File

    /// Starts loading the library file. Changes made before it has loaded wait for it.
    public func open(_ url: URL) {
        guard self.url == nil else { return }
        self.url = url
        loading = Task { [weak self] in
            enum Outcome: Sendable { case none, loaded(LibraryData), unreadable(kept: Bool) }
            let result = await Task.detached(priority: .userInitiated) { () -> Outcome in
                guard FileManager.default.fileExists(atPath: url.path) else { return .none }
                if let d = try? Data(contentsOf: url), let lib = try? JSONDecoder().decode(LibraryData.self, from: d) { return .loaded(lib) }
                return .unreadable(kept: ShowFile.backupUnreadable(url) != nil)
            }.value
            guard let self else { return }
            switch result {
            case .none: break
            case .loaded(let lib):
                self.data = lib
                self.refresh()
                self.check()
            case .unreadable(let kept):
                self.notice = "The library file could not be read." + (kept ? " A copy was kept next to it." : "")
                // Without a safe copy the old file is never written over.
                if !kept { self.url = nil }
            }
        }
    }

    /// Waits for loading and scanning to finish (tests).
    public func settle() async {
        await loading?.value
        while let s = scan { await s.value }
    }

    private func changed() {
        refresh()
        needsSave = true
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            self?.write(wait: false)
        }
    }

    /// Writes pending changes now (app termination).
    public func saveNow() {
        saveTask?.cancel()
        write(wait: true)
    }

    private func write(wait: Bool) {
        guard needsSave, let url else {
            if wait { saveQueue.sync {} }
            return
        }
        needsSave = false
        let data = self.data
        let job: @Sendable () -> Void = {
            if let d = try? JSONEncoder().encode(data) { try? ShowFile.writeAtomically(d, to: url) }
        }
        if wait { saveQueue.sync(execute: job) } else { saveQueue.async(execute: job) }
    }

    private func refresh() {
        allTags = data.allTags
        if let t = filter.tag, !allTags.contains(t) { filter.tag = nil }
        refilter()
        let ids = Set(data.items.map(\.id))
        if !selection.isSubset(of: ids) { selection.formIntersection(ids) }
        if !missing.isSubset(of: ids) { missing.formIntersection(ids) }
    }

    private func refilter() { visible = filter.apply(to: data.items, missing: missing) }

    // MARK: Adding files

    public var isScanning: Bool { scanCount != nil }

    /// Adds files and everything inside folders. Folders are remembered for `rescan()`.
    public func add(_ urls: [URL]) { startScan(urls, rescan: false) }

    /// Looks for new files in the folders added before, and checks every file again.
    public func rescan() { startScan([], rescan: true) }

    public func stopScan() { scan?.cancel() }

    private func startScan(_ urls: [URL], rescan: Bool) {
        let previous = scan
        scanCount = scanCount ?? 0
        notice = nil
        scanSerial += 1
        let serial = scanSerial
        scan = Task { [weak self] in
            await self?.loading?.value
            await withTaskCancellationHandler { await previous?.value } onCancel: { previous?.cancel() }
            await self?.runScan(urls, rescan: rescan)
            if let self, self.scanSerial == serial { self.scan = nil; self.scanCount = nil }
        }
    }

    private func runScan(_ urls: [URL], rescan: Bool) async {
        if rescan { await runCheck() }
        let folders = data.folders
        let known = Set(data.items.map(\.ref.path))
        let work = Task.detached(priority: .userInitiated) { [weak self] () -> (items: [MediaItem], folders: [MediaRef]) in
            // The saved path first: a bookmark may resolve to another spelling of it (symlinks) and list files twice.
            let roots = rescan ? folders.map { f in
                FileManager.default.fileExists(atPath: f.path) ? URL(fileURLWithPath: f.path) : f.resolveURL()
            } : urls
            let files = LibraryScanner.mediaFiles(in: roots) { n in
                Task { @MainActor [weak self] in if self?.scanCount != nil { self?.scanCount = n } }
            }
            let items = LibraryScanner.items(for: files, known: known)
            let new = rescan ? [] : urls.filter { url in
                (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
                    && !folders.contains { $0.path == url.standardizedFileURL.path }
            }
            return (items, new.map { MediaRef(url: $0.standardizedFileURL) })
        }
        let found = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
        let added = data.insert(found.items)
        data.folders += found.folders
        if added > 0 || !found.folders.isEmpty { changed() }
        let gone = missing.count
        notice = (added == 0 ? "No new files" : "\(added) file\(added == 1 ? "" : "s") added")
            + (rescan && gone > 0 ? ", \(gone) missing" : "") + (Task.isCancelled ? " (stopped)" : "")
    }

    // MARK: Missing files

    /// Checks every file in the background, following the ones that moved.
    public func check() { Task { await runCheck() } }

    private func runCheck() async {
        let items = data.items
        let result = await Task.detached(priority: .utility) { LibraryScanner.check(items) }.value
        if !result.moved.isEmpty { data.relink(result.moved) }
        if missing != result.missing { missing = result.missing }
        if result.moved.isEmpty { refresh() } else { changed() }
    }

    /// Points an item at a file the user picked.
    public func locate(_ id: UUID, at url: URL) {
        data.relink([id: MediaRef(url: url.standardizedFileURL)])
        missing.remove(id)
        changed()
    }

    /// Items ready to be placed on the grid, noting the ones whose file is gone.
    func available(_ ids: [UUID]) -> [MediaItem] {
        let wanted = Set(ids)
        let list = data.items.filter { wanted.contains($0.id) }
        let gone = list.filter { !FileManager.default.fileExists(atPath: $0.ref.resolveURL().path) }
        guard !gone.isEmpty else { return list }
        missing.formUnion(gone.map(\.id))
        refilter()
        notice = gone.count == 1 ? "“\(gone[0].name)” can’t be found" : "\(gone.count) files can’t be found"
        return list.filter { !missing.contains($0.id) }
    }

    // MARK: Editing

    public func remove(_ ids: Set<UUID>) {
        data.remove(ids)
        changed()
    }

    public func setTag(_ tag: String, on: Bool, for ids: Set<UUID>) {
        data.setTag(tag, on: on, for: ids)
        changed()
    }

    // MARK: Selection

    /// Finder-style click: plain selects one, ⌘ toggles, ⇧ extends from the first selected item.
    func click(_ id: UUID, command: Bool, shift: Bool) {
        if command {
            if selection.remove(id) == nil { selection.insert(id) }
        } else if shift, let a = visible.firstIndex(where: { selection.contains($0.id) }),
                  let b = visible.firstIndex(where: { $0.id == id }) {
            selection = Set(visible[min(a, b)...max(a, b)].map(\.id))
        } else {
            selection = [id]
        }
    }

    /// What an action on `id` applies to: the selection when `id` is part of it. In library order.
    func targets(for id: UUID) -> [UUID] {
        guard selection.contains(id), selection.count > 1 else { return [id] }
        return visible.map(\.id).filter(selection.contains)
    }
}

// MARK: - Placing library items on the grid

extension AppModel {
    /// Puts library items on the grid: the first in `ref` (replacing what is there), the rest in the
    /// empty cells to its right in the same bank. Returns how many were placed.
    @discardableResult
    public func placeLibraryItems(_ ids: [UUID], at ref: CellRef) -> Int {
        guard show.layers.indices.contains(ref.layer), show.columns(inBank: ref.bank).contains(ref.column) else { return 0 }
        let items = library.available(ids)
        guard !items.isEmpty else { return 0 }
        let free = show.columns(inBank: ref.bank).filter { $0 > ref.column && show.layers[ref.layer].clip(at: $0) == nil }
        let placed = Array(zip([ref.column] + free, items))
        for (column, item) in placed { setCell(layer: ref.layer, column: column, clip: item.clip) }
        select(ref)
        if placed.count < items.count { library.notice = "\(placed.count) of \(items.count) placed: no more empty cells to the right" }
        return placed.count
    }

    /// Adds items to the empty cells of the selected layer, starting at the selected cell.
    public func addLibraryItemsToGrid(_ ids: [UUID]) {
        let start = CellRef(layer: selectedLayer, bank: show.visibleBank, slot: selectedCell?.slot ?? 0)
        guard let ref = nextEmptyCell(from: start, includingStart: true) else {
            library.notice = "Layer \(selectedLayer + 1) has no empty cell in this bank"
            return
        }
        placeLibraryItems(ids, at: ref)
    }

    public func chooseLibraryFiles() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.movie, .image, .folder]
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.prompt = "Add"
        panel.message = "Choose folders, videos or images for the media library"
        guard panel.runModal() == .OK else { return }
        library.add(panel.urls)
    }

    func locateLibraryItem(_ id: UUID) {
        guard let item = library.item(id) else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [item.isVideo ? .movie : .image]
        panel.message = "Find “\(item.ref.fileName)”"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        library.locate(id, at: url)
    }

    func promptLibraryTag(for ids: [UUID]) {
        guard let tag = promptText("New tag", "") else { return }
        library.setTag(tag, on: true, for: Set(ids))
    }
}
