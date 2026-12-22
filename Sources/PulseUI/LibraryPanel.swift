import SwiftUI
import AppKit
import UniformTypeIdentifiers
import PulseCore

/// The media library: add folders, search, tag, and drag files onto the grid.
struct LibraryPanel: View {
    let model: AppModel
    @State private var dropTargeted = false

    /// Drag payload: this prefix, then item ids separated by commas.
    static let dragPrefix = "pulsedeck.library:"

    static func dragPayload(_ ids: [UUID]) -> String { dragPrefix + ids.map(\.uuidString).joined(separator: ",") }

    static func ids(fromPayload s: String) -> [UUID]? {
        guard s.hasPrefix(dragPrefix) else { return nil }
        return s.dropFirst(dragPrefix.count).split(separator: ",").compactMap { UUID(uuidString: String($0)) }
    }

    var body: some View {
        let library = model.library
        Panel("Library", systemImage: "photo.on.rectangle.angled", tone: .accent) {
            HStack(spacing: 6) {
                Button { model.chooseLibraryFiles() } label: { Label("Add…", systemImage: "folder.badge.plus") }
                    .buttonStyle(ChipButtonStyle(height: 22))
                    .help("Add folders, videos or images. You can also drop them here from Finder.")
                Menu {
                    Button("Rescan folders") { library.rescan() }.disabled(library.isScanning)
                    Button("Remove missing files (\(library.missing.count))") { library.remove(library.missing) }
                        .disabled(library.missing.isEmpty)
                } label: { Image(systemName: "ellipsis") }
                    .menuStyle(.button).menuIndicator(.hidden)
                    .buttonStyle(ChipButtonStyle(height: 22))
                    .fixedSize()
                    .accessibilityLabel("More library actions")
            }
        } content: {
            VStack(alignment: .leading, spacing: 8) {
                LibraryFilterBar(library: library)
                LibraryStatus(library: library)
                if library.items.isEmpty { emptyState } else { grid }
            }
        }
        .overlay {
            if dropTargeted {
                RoundedRectangle(cornerRadius: Theme.corner, style: .continuous).strokeBorder(Theme.accent, lineWidth: 2)
            }
        }
        .onDrop(of: [.fileURL], isTargeted: $dropTargeted) { providers in
            Task {
                var urls: [URL] = []
                for p in providers { if let url = await p.fileURL() { urls.append(url) } }
                if !urls.isEmpty { library.add(urls) }
            }
            return true
        }
    }

    private var emptyState: some View {
        VStack(spacing: 6) {
            Image(systemName: "folder").font(Theme.ui(22)).foregroundStyle(Theme.textDim)
            Text("Drop a folder of videos or images here").font(Theme.ui(12, .semibold)).foregroundStyle(Theme.text)
            Text("The library is shared by all your shows. Files stay where they are.")
                .font(Theme.caption).foregroundStyle(Theme.textDim).multilineTextAlignment(.center)
            Button { model.chooseLibraryFiles() } label: { Label("Add files or folders…", systemImage: "folder.badge.plus") }
                .buttonStyle(ChipButtonStyle(isOn: true, height: 28))
                .padding(.top, 6)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var grid: some View {
        let library = model.library
        return ScrollView(.vertical) {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 96, maximum: 160), spacing: 6)], spacing: 8) {
                ForEach(library.visible) { item in
                    LibraryTile(model: model, item: item, isSelected: library.selection.contains(item.id),
                                isMissing: library.missing.contains(item.id))
                }
            }
            .padding(.trailing, 4)
        }
        .overlay {
            if library.visible.isEmpty {
                Text("Nothing matches").font(Theme.ui(12)).foregroundStyle(Theme.textDim)
            }
        }
    }
}

private struct LibraryFilterBar: View {
    @Bindable var library: MediaLibrary

    var body: some View {
        VStack(spacing: 6) {
            HStack(spacing: 6) {
                TextField("Search names, folders and tags", text: $library.filter.text)
                    .darkField()
                    // Hand the keyboard back to the show (1–8, T, F, B) once the search is typed.
                    .onSubmit { NSApp.keyWindow?.makeFirstResponder(nil) }
                    .onExitCommand { NSApp.keyWindow?.makeFirstResponder(nil) }
                if library.filter.isActive {
                    Button { library.filter = LibraryFilter() } label: { Image(systemName: "xmark") }
                        .buttonStyle(ChipButtonStyle(height: 24))
                        .help("Clear the search and filters")
                        .accessibilityLabel("Clear the search and filters")
                }
            }
            HStack(spacing: 6) {
                PillPicker(options: LibraryFilter.Kind.allCases.map { ($0, $0.displayName) }, selection: $library.filter.kind, height: 22)
                DarkMenu(title: library.filter.missingOnly ? "Missing" : (library.filter.tag ?? "All tags"), systemImage: "tag") {
                    Button("All tags") { library.filter.tag = nil; library.filter.missingOnly = false }
                    if !library.missing.isEmpty {
                        Button("Missing files") { library.filter.tag = nil; library.filter.missingOnly = true }
                    }
                    Divider()
                    ForEach(library.allTags, id: \.self) { tag in
                        Button(tag) { library.filter.tag = tag; library.filter.missingOnly = false }
                    }
                }
                .frame(maxWidth: 130)
            }
        }
    }
}

private struct LibraryStatus: View {
    let library: MediaLibrary

    var body: some View {
        HStack(spacing: 6) {
            if let n = library.scanCount {
                ProgressView().controlSize(.mini)
                Text("Scanning, \(n) found")
                Button("Stop") { library.stopScan() }.buttonStyle(ChipButtonStyle(height: 20, fontSize: 11))
            } else {
                Text(summary)
            }
            Spacer(minLength: 0)
            if !library.missing.isEmpty, !library.isScanning {
                Label("\(library.missing.count) missing", systemImage: "exclamationmark.triangle.fill").foregroundStyle(Theme.amber)
            }
        }
        .font(Theme.caption.monospacedDigit())
        .foregroundStyle(Theme.textDim)
        .lineLimit(1)
        .frame(height: 20)
    }

    private var summary: String {
        if let notice = library.notice { return notice }
        let total = library.items.count
        let shown = library.filter.isActive ? "\(library.visible.count) of \(total)" : "\(total)"
        let count = "\(shown) file\(total == 1 ? "" : "s")"
        return library.selection.count > 1 ? "\(count), \(library.selection.count) selected" : count
    }
}

private struct LibraryTile: View {
    let model: AppModel
    let item: MediaItem
    let isSelected: Bool
    let isMissing: Bool
    @State private var thumb: NSImage?

    var body: some View {
        let library = model.library
        VStack(alignment: .leading, spacing: 0) {
            ClipArtwork(clip: item.clip, thumbnail: thumb)
                .aspectRatio(16.0 / 9, contentMode: .fit)
                .clipped()
                .overlay {
                    if isMissing { Badge(text: "Missing", color: Theme.amber, systemImage: "exclamationmark.triangle.fill") }
                }
            // Selected: the caption is a cyan block.
            VStack(alignment: .leading, spacing: 0) {
                Text(item.name).font(Theme.ui(11, isSelected ? .semibold : .medium))
                    .foregroundStyle(isSelected ? Theme.onAccent : Theme.text)
                    .truncationMode(.middle)
                Text(item.tags.isEmpty ? item.folder : item.tags.joined(separator: ", "))
                    .font(Theme.caption).foregroundStyle(isSelected ? Theme.onAccent : Theme.textDim)
            }
            .lineLimit(1)
            .padding(.horizontal, 6).padding(.vertical, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(isSelected ? Theme.accent : Theme.panelRaised)
        }
        .clipShape(RoundedRectangle(cornerRadius: Theme.smallCorner, style: .continuous))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .contentShape(Rectangle())
        .onTapGesture {
            NSApp.keyWindow?.makeFirstResponder(nil)
            library.notice = nil
            let event = NSApp.currentEvent
            if event?.clickCount == 2 {
                model.addLibraryItemsToGrid([item.id])
            } else {
                library.click(item.id, command: event?.modifierFlags.contains(.command) == true,
                              shift: event?.modifierFlags.contains(.shift) == true)
            }
        }
        .onDrag { NSItemProvider(object: LibraryPanel.dragPayload(library.targets(for: item.id)) as NSString) }
        .rightClickMenu { menuItems() }
        .task(id: item.ref.path) {
            guard !isMissing else { return }
            thumb = await ThumbnailCache.shared.thumbnail(for: item.clip.content, size: .small)
        }
        .help("\(item.ref.path)\nDrag onto the grid, or double-click to add it to the selected layer.")
    }

    private func menuItems() -> [RCItem] {
        let model = self.model, library = model.library, item = self.item
        let ids = library.targets(for: item.id), set = Set(ids)
        let title = ids.count == 1 ? item.name : "\(ids.count) files"
        let tagged = library.items.filter { set.contains($0.id) }
        var tags: [RCItem] = library.allTags.map { (tag: String) -> RCItem in
            let on = tagged.allSatisfy { $0.tags.contains(tag) }
            return .action(tag, symbol: on ? "checkmark" : nil) { library.setTag(tag, on: !on, for: set) }
        }
        if !tags.isEmpty { tags.append(.separator) }
        tags.append(.action("New tag…", symbol: "plus") { model.promptLibraryTag(for: ids) })
        var items: [RCItem] = [
            .header(title),
            .action("Add to grid", symbol: "square.grid.3x3") { model.addLibraryItemsToGrid(ids) },
            .submenu("Tags", symbol: "tag", tags),
        ]
        if ids.count == 1 {
            if isMissing {
                items.append(.action("Locate file…", symbol: "magnifyingglass") { model.locateLibraryItem(item.id) })
            } else {
                items.append(.action("Show in Finder", symbol: "folder") {
                    NSWorkspace.shared.activateFileViewerSelecting([item.ref.resolveURL()])
                })
            }
        }
        items += [.separator, .action("Remove from library", symbol: "minus.circle", destructive: true,
                                      help: "The files stay on disk, and clips already on the grid keep working.") { library.remove(set) }]
        return items
    }
}

private extension NSItemProvider {
    @MainActor func fileURL() async -> URL? {
        guard canLoadObject(ofClass: URL.self) else { return nil }
        return await withCheckedContinuation { c in
            _ = loadObject(ofClass: URL.self) { url, _ in c.resume(returning: url) }
        }
    }
}
