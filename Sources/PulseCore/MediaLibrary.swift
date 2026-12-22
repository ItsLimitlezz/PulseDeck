import Foundation

// MARK: - Media library
//
// A list of the user's video and image files with tags, kept in its own file and
// shared by every show. Shows never depend on it: a clip placed on the grid
// carries its own `MediaRef`. Everything here is pure or plain file access and
// runs off the main actor; `PulseUI.MediaLibrary` is the live store.

public struct MediaItem: Codable, Sendable, Equatable, Identifiable {
    public var id: UUID = UUID()
    public var ref: MediaRef
    public var tags: [String] = []

    public init(ref: MediaRef, tags: [String] = []) {
        self.ref = ref
        self.tags = tags
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        ref = try c.decode(MediaRef.self, forKey: .ref)
        tags = try c.decodeIfPresent([String].self, forKey: .tags) ?? []
    }

    public var isVideo: Bool { MediaTypes.video.contains((ref.path as NSString).pathExtension.lowercased()) }
    /// File name without extension.
    public var name: String { (ref.fileName as NSString).deletingPathExtension }
    /// Name of the folder the file is in.
    public var folder: String { ((ref.path as NSString).deletingLastPathComponent as NSString).lastPathComponent }

    /// A new clip that plays this file.
    public var clip: Clip { Clip(name: name, content: isVideo ? .video(ref) : .image(ref)) }

    /// Library order: by name, then path.
    static func precedes(_ a: MediaItem, _ b: MediaItem) -> Bool {
        switch a.ref.fileName.localizedStandardCompare(b.ref.fileName) {
        case .orderedAscending: true
        case .orderedDescending: false
        case .orderedSame: a.ref.path < b.ref.path
        }
    }
}

/// The library file.
public struct LibraryData: Codable, Sendable, Equatable {
    public var version: Int = 1
    /// Sorted by name.
    public private(set) var items: [MediaItem] = []
    /// Folders the user added, scanned again by "Rescan folders".
    public var folders: [MediaRef] = []

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decodeIfPresent(Int.self, forKey: .version) ?? 1
        items = try c.decodeIfPresent([MediaItem].self, forKey: .items) ?? []
        folders = try c.decodeIfPresent([MediaRef].self, forKey: .folders) ?? []
    }

    /// Every tag in use, sorted.
    public var allTags: [String] {
        Set(items.flatMap(\.tags)).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    /// Adds files that are not in the library yet. `sorted` must come from `LibraryScanner.items`.
    /// Returns how many were new.
    @discardableResult
    public mutating func insert(_ sorted: [MediaItem]) -> Int {
        var known = Set(items.map(\.ref.path))
        let new = sorted.filter { known.insert($0.ref.path).inserted }
        guard !new.isEmpty else { return 0 }
        var merged: [MediaItem] = []
        merged.reserveCapacity(items.count + new.count)
        var i = 0
        for item in new {
            while i < items.count, !MediaItem.precedes(item, items[i]) { merged.append(items[i]); i += 1 }
            merged.append(item)
        }
        merged.append(contentsOf: items[i...])
        items = merged
        return new.count
    }

    public mutating func remove(_ ids: Set<UUID>) { items.removeAll { ids.contains($0.id) } }

    public mutating func setTag(_ tag: String, on: Bool, for ids: Set<UUID>) {
        let tag = tag.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !tag.isEmpty else { return }
        for i in items.indices where ids.contains(items[i].id) {
            let has = items[i].tags.contains(tag)
            if on, !has { items[i].tags.append(tag) }
            if !on, has { items[i].tags.removeAll { $0 == tag } }
        }
    }

    /// Points items at new files (moved or located again). If a file is already listed under
    /// another item, the two become one and keep all their tags.
    public mutating func relink(_ refs: [UUID: MediaRef]) {
        guard !refs.isEmpty else { return }
        for i in items.indices { if let r = refs[items[i].id] { items[i].ref = r } }
        var first: [String: Int] = [:]
        var kept: [MediaItem] = []
        for item in items {
            if let j = first[item.ref.path] {
                kept[j].tags += item.tags.filter { !kept[j].tags.contains($0) }
                // Keep the id the user may have selected: the relinked item's.
                if refs[item.id] != nil { kept[j].id = item.id }
            } else {
                first[item.ref.path] = kept.count
                kept.append(item)
            }
        }
        items = kept.sorted(by: MediaItem.precedes)
    }
}

/// What the library panel shows.
public struct LibraryFilter: Sendable, Equatable {
    public enum Kind: String, CaseIterable, Sendable, Identifiable {
        case all, videos, images
        public var id: String { rawValue }
        public var displayName: String { rawValue.capitalized }
    }

    /// Every word must appear in the file name, its folder's name or a tag.
    public var text: String = ""
    public var kind: Kind = .all
    /// Only items with this tag (nil = any).
    public var tag: String?
    public var missingOnly: Bool = false

    public init() {}
    public var isActive: Bool { self != LibraryFilter() }

    public func apply(to items: [MediaItem], missing: Set<UUID>) -> [MediaItem] {
        guard isActive else { return items }
        let words = text.split(whereSeparator: \.isWhitespace).map { Self.fold($0) }
        return items.filter { item in
            if kind != .all, item.isVideo != (kind == .videos) { return false }
            if let tag, !item.tags.contains(tag) { return false }
            if missingOnly, !missing.contains(item.id) { return false }
            guard !words.isEmpty else { return true }
            let hay = Self.fold("\(item.name)\n\(item.folder)\n\(item.tags.joined(separator: "\n"))")
            return words.allSatisfy { hay.contains($0) }
        }
    }

    private static func fold(_ s: some StringProtocol) -> String {
        s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }
}

/// File system side of the library. Blocking: call off the main actor.
public enum LibraryScanner {
    /// Supported media files in `urls`, looking inside folders (hidden files and packages are skipped).
    /// Stops early, returning what it has, when the current task is cancelled.
    public static func mediaFiles(in urls: [URL], progress: (Int) -> Void = { _ in }) -> [URL] {
        var found: [URL] = []
        func consider(_ url: URL) {
            let ext = url.pathExtension.lowercased()
            guard MediaTypes.video.contains(ext) || MediaTypes.image.contains(ext) else { return }
            found.append(url)
            if found.count % 50 == 0 { progress(found.count) }
        }
        for url in urls {
            var isFolder: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder) else { continue }
            guard isFolder.boolValue else { consider(url); continue }
            let files = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.isRegularFileKey],
                                                       options: [.skipsHiddenFiles, .skipsPackageDescendants])
            while let file = files?.nextObject() as? URL {
                if Task.isCancelled { return found }
                if (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true { consider(file) }
            }
        }
        progress(found.count)
        return found
    }

    /// New library items (with bookmarks) for files not in `known`, in library order.
    public static func items(for files: [URL], known: Set<String>) -> [MediaItem] {
        var seen = known
        return files.map(\.standardizedFileURL).filter { seen.insert($0.path).inserted }
            .map { MediaItem(ref: MediaRef(url: $0)) }
            .sorted(by: MediaItem.precedes)
    }

    /// Finds out which files are gone and which only moved (their bookmark still leads to them).
    public static func check(_ items: [MediaItem]) -> (missing: Set<UUID>, moved: [UUID: MediaRef]) {
        var missing: Set<UUID> = [], moved: [UUID: MediaRef] = [:]
        for item in items where !FileManager.default.fileExists(atPath: item.ref.path) {
            let url = item.ref.resolveURL()
            // A bookmark follows a deleted file into the Trash; that still counts as gone.
            let trashed = url.pathComponents.contains { $0 == ".Trash" || $0 == ".Trashes" }
            if url.path != item.ref.path, !trashed, FileManager.default.fileExists(atPath: url.path) {
                moved[item.id] = MediaRef(url: url)
            } else {
                missing.insert(item.id)
            }
        }
        return (missing, moved)
    }
}
