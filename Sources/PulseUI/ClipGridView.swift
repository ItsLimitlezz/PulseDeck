import SwiftUI
import AppKit
import UniformTypeIdentifiers
import PulseCore

/// The visible bank: every layer × 8 columns. The top layer (highest index) is drawn on the top row.
struct ClipGridView: View {
    let model: AppModel
    var headerWidth: CGFloat = 156
    var cellSize: CGSize
    /// Height for the layer rows when they don't all fit; they scroll under the column headers.
    var scrollHeight: CGFloat?

    static let spacing: CGFloat = 6
    static let columnHeaderHeight: CGFloat = ColumnHeader.height

    var body: some View {
        let effective = model.play.effectiveColumns
        let ap = model.show.autopilot
        let editing = model.isEditingAutoVJPool
        let editCols = editing && ap.clipMode == .columns
        let editCells = editing && ap.clipMode == .mixLayers
        let markCols = !editing && ap.enabled && ap.changeColumns && ap.clipMode == .columns
        let markCells = !editing && ap.enabled && ap.changeColumns && ap.clipMode == .mixLayers
        let first = model.show.visibleBank * Show.columnCount
        VStack(alignment: .leading, spacing: Self.spacing) {
            BankBar(model: model)
            HStack(spacing: Self.spacing) {
                Group {
                    if editing {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Auto VJ pool").font(Theme.ui(12, .semibold)).foregroundStyle(Theme.accent)
                            Text(editCols ? "Click the headers" : "Click the cells").font(Theme.caption).foregroundStyle(Theme.textBody)
                        }
                        .help("Auto VJ pool editing is on while the Auto VJ tab is open. Turn off “Edit pool on the grid” to trigger normally.")
                    } else {
                        LayerCountControl(model: model)
                    }
                }
                .frame(width: headerWidth, alignment: .leading)
                // Views are identified by position in the bank, so a drag survives flipping banks.
                ForEach(0..<Show.columnCount, id: \.self) { slot in
                    let c = first + slot
                    ColumnHeader(model: model, column: c,
                                 isLive: model.show.layers.contains { $0.activeColumn == c && $0.clip(at: c) != nil },
                                 hasContent: model.columnHasContent(c),
                                 lookName: model.show.columnLooks.indices.contains(c) ? model.show.columnLooks[c] : nil,
                                 hasScene: model.show.columnFX.indices.contains(c) && model.show.columnFX[c] != nil,
                                 pool: editCols ? .editing(model.isColumnInAutoPool(c))
                                     : (markCols ? .marked(model.isColumnInAutoPool(c)) : .none))
                        .frame(width: cellSize.width)
                }
            }
            let rows = VStack(alignment: .leading, spacing: Self.spacing) {
            ForEach(Array(model.show.layers.enumerated().reversed()), id: \.element.id) { li, layer in
                let anySolo = model.show.layers.contains(where: \.solo)
                let audible = !layer.bypass && (!anySolo || layer.solo)
                HStack(spacing: Self.spacing) {
                    LayerHeader(model: model, index: li, layer: layer, isSelected: model.selectedLayer == li,
                                isPlaying: effective.indices.contains(li) && effective[li] != nil)
                        .frame(width: headerWidth, height: cellSize.height)
                    ForEach(0..<Show.columnCount, id: \.self) { slot in
                        let c = first + slot
                        let ref = CellRef(layer: li, column: c)
                        CellView(model: model, ref: ref, clip: layer.clip(at: c),
                                 isPlaying: effective.indices.contains(li) && effective[li] == c,
                                 isTriggerOrigin: layer.activeColumn == c,
                                 isSelected: model.selectedCell == ref,
                                 pool: editCells ? .editing(model.isCellInAutoPool(ref))
                                     : (markCells && layer.clip(at: c) != nil ? .marked(model.isCellInAutoPool(ref))
                                        : (editCols ? .editing(model.isColumnInAutoPool(c)).dimOnly : .none)))
                            .frame(width: cellSize.width, height: cellSize.height)
                    }
                }
                .opacity(audible ? 1 : 0.42)
            }
            }
            if let scrollHeight {
                ScrollViewReader { scroller in
                    ScrollView(.vertical) { rows.frame(maxWidth: .infinity, alignment: .leading) }
                        .frame(height: scrollHeight)
                        .onChange(of: model.selectedLayer, initial: true) { _, li in
                            if model.show.layers.indices.contains(li) { scroller.scrollTo(model.show.layers[li].id) }
                        }
                }
            } else {
                rows
            }
        }
    }
}

/// "Layers" with buttons to add one or remove the selected one.
private struct LayerCountControl: View {
    let model: AppModel

    var body: some View {
        HStack(spacing: 4) {
            Text("Layers").font(Theme.label).foregroundStyle(Theme.textBody)
            Spacer(minLength: 0)
            Button { model.confirmRemoveLayer(model.selectedLayer) } label: { Image(systemName: "minus") }
                .buttonStyle(ChipButtonStyle(height: 22))
                .disabled(!model.canRemoveLayer)
                .opacity(model.canRemoveLayer ? 1 : 0.4)
                .help(model.canRemoveLayer ? "Remove layer \(model.selectedLayer + 1), the selected one" : "A show has at least \(Show.layerCount) layers")
                .accessibilityLabel("Remove selected layer")
            Button { model.addLayer() } label: { Image(systemName: "plus") }
                .buttonStyle(ChipButtonStyle(height: 22))
                .disabled(!model.canAddLayer)
                .opacity(model.canAddLayer ? 1 : 0.4)
                .help(model.canAddLayer ? "Add a layer on top (up to \(Show.maxLayerCount))" : "A show has at most \(Show.maxLayerCount) layers")
                .accessibilityLabel("Add layer")
        }
    }
}

// MARK: - Column header

private struct ColumnHeader: View {
    let model: AppModel
    let column: Int
    let isLive: Bool
    let hasContent: Bool
    let lookName: String?
    let hasScene: Bool
    let pool: PoolMark
    @State private var hover = false

    static let height: CGFloat = 34
    /// 1...8, as shown and as on the keyboard.
    private var number: Int { Bank.slot(ofColumn: column) + 1 }

    var body: some View {
        Button {
            if case .editing = pool { model.toggleColumnInAutoPool(column) } else { model.triggerColumn(column) }
        } label: {
            VStack(spacing: 0) {
                HStack(spacing: 4) {
                    if !pool.isEditing {   // a click picks the column instead of playing it
                        Image(systemName: "play.fill").font(Theme.ui(8, .semibold))
                    }
                    Text("\(number)").font(Theme.ui(13, .semibold))
                    if hasScene && lookName == nil {
                        Image(systemName: "wand.and.stars").font(Theme.ui(9, .semibold))
                    }
                }
                if let lookName {
                    Text(lookName)
                        .font(Theme.ui(10.5, .medium))
                        .lineLimit(1)
                        .minimumScaleFactor(0.9)
                        .foregroundStyle(isLive ? Theme.onAccent : Theme.textBody)
                }
            }
            .padding(.horizontal, 3)
            .foregroundStyle(isLive ? Theme.onAccent : (hasContent ? Theme.text : Theme.textDim))
            .frame(maxWidth: .infinity, minHeight: Self.height, maxHeight: Self.height)
            .background(
                RoundedRectangle(cornerRadius: Theme.smallCorner, style: .continuous)
                    .fill(isLive ? Theme.accent : (hover ? Theme.controlHover : Theme.control))
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(pool.isExcludedWhileEditing ? 0.35 : 1)
        .overlay(alignment: .topLeading) { PoolBadge(mark: pool, compact: true).offset(x: -3, y: -4) }
        .overlay(alignment: .topTrailing) {
            if hover && hasScene && !pool.isEditing {
                Button { model.clearColumnScene(column) } label: {
                    Image(systemName: "xmark")
                        .font(Theme.ui(8, .semibold))
                        .foregroundStyle(Theme.onAccent)
                        .frame(width: 16, height: 16)
                        .background(Circle().fill(Theme.soft))
                }
                .buttonStyle(.plain)
                .offset(x: 4, y: -4)
                .help("Clear this column's look / FX scene (clips stay)")
            }
        }
        .onHover { hover = $0 }
        .rightClickMenu {
            let model = self.model, column = self.column, number = self.number
            return [
                .action("Trigger column \(number)", symbol: "play.fill") { model.triggerColumn(column) },
                .submenu("Apply Genre Look", symbol: "wand.and.stars", GenreLook.all.map { look in
                    .action("\(look.name)  ·  \(Int(look.bpmMin))–\(Int(look.bpmMax)) BPM") { model.applyLook(look, toColumn: column) }
                }),
                .separator,
                .action("Clear look / FX scene", symbol: "xmark.circle", enabled: hasScene || lookName != nil) {
                    model.clearColumnScene(column)
                },
                .action("Remove all clips in column \(number)", symbol: "trash", destructive: true) {
                    for l in model.show.layers.indices { model.setCell(layer: l, column: column, clip: nil) }
                },
            ]
        }
        .help(helpText)
    }

    private var helpText: String {
        if case .editing(let inPool) = pool {
            return "Column \(number) is \(inPool ? "in" : "not in") the Auto VJ pool — click to \(inPool ? "exclude" : "include") it"
        }
        var t = "Trigger column \(number) on every layer (key \(number))"
        if let lookName { t += " — \(lookName) look: switches the master FX scene" }
        else if hasScene { t += " — switches the master FX scene" }
        return t + ". Right-click for looks."
    }
}

// MARK: - Layer header

private struct LayerHeader: View {
    let model: AppModel
    let index: Int
    let layer: Layer
    let isSelected: Bool
    let isPlaying: Bool

    var body: some View {
        // Cyan title: the layer you are editing. The number turns magenta while the layer has a clip playing.
        let shape = RoundedRectangle(cornerRadius: Theme.smallCorner, style: .continuous)
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 5) {
                Text("L\(index + 1)")
                    .font(Theme.ui(11, .semibold))
                    .foregroundStyle(isSelected && !isPlaying ? Theme.text : Theme.onAccent)
                    .padding(.horizontal, 5)
                    .frame(height: 16)
                    .background(RoundedRectangle(cornerRadius: Theme.innerCorner, style: .continuous)
                        .fill(isPlaying ? Theme.playing : (isSelected ? Theme.background : Theme.textDim)))
                    .accessibilityLabel("Layer \(index + 1)" + (isPlaying ? ", playing" : ""))
                Text(layer.name)
                    .font(Theme.ui(12, .semibold))
                    .foregroundStyle(isSelected ? Theme.onAccent : Theme.text)
                    .lineLimit(1)
                    .layoutPriority(1)
                Spacer(minLength: 2)
                Group {
                    if layer.blend != .normal || layer.autoAdvanceBars > 0 {
                        Text([layer.blend != .normal ? layer.blend.displayName : nil,
                              layer.autoAdvanceBars > 0 ? "auto \(layer.autoAdvanceBars)" : nil].compactMap { $0 }.joined(separator: ", "))
                            .font(Theme.ui(10.5, .medium))
                            .foregroundStyle(isSelected ? Theme.onAccent : Theme.textBody)
                            .lineLimit(1)
                    }
                }
            }
            .padding(.horizontal, 6)
            .frame(height: 22)
            .background(isSelected ? Theme.accent : .clear)
            HStack(spacing: 3) {
                BarSlider("", value: model.layerBinding(index, \.opacity, fallback: 1), range: 0...1, defaultValue: 1,
                          color: Theme.accent, format: BarSlider.percent)
                    .frame(height: 20)
                small("B", on: layer.bypass, color: Theme.red, help: "Bypass layer") {
                    model.show.layers[index].bypass.toggle()
                }
                small("S", on: layer.solo, color: Theme.amber, help: "Solo layer") {
                    model.show.layers[index].solo.toggle()
                }
                small("✕", on: false, color: Theme.soft, help: "Clear layer (stop playing)") {
                    model.clearLayer(index)
                }
            }
            .padding(.horizontal, 6)
            .frame(maxHeight: .infinity)
        }
        .background(Theme.panelRaised)
        .clipShape(shape)
        .contentShape(Rectangle())
        .onTapGesture { model.selectedLayer = index }
        .rightClickMenu {
            let model = self.model, index = self.index
            return [
                .action("Clear layer", symbol: "stop.fill") { model.clearLayer(index) },
                .separator,
                .action("Add layer on top", symbol: "plus", enabled: model.canAddLayer) { model.addLayer() },
                .action("Remove layer…", symbol: "trash", destructive: true, enabled: model.canRemoveLayer) { model.confirmRemoveLayer(index) },
            ]
        }
    }

    private func small(_ t: String, on: Bool, color: Color, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(t)
                .font(Theme.ui(11, .semibold))
                .foregroundStyle(on ? Theme.onAccent : Theme.textBody)
                .frame(width: 20, height: 20)
                .background(RoundedRectangle(cornerRadius: Theme.innerCorner, style: .continuous).fill(on ? color : Theme.control))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(help)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

// MARK: - Cell

struct CellView: View {
    let model: AppModel
    let ref: CellRef
    let clip: Clip?
    let isPlaying: Bool
    let isTriggerOrigin: Bool
    let isSelected: Bool
    var pool: PoolMark = .none

    @State private var hover = false
    @State private var dropTargeted = false
    /// Tagged with its file, so a cell never shows the clip of the bank it came from.
    @State private var thumb: (path: String, image: NSImage)?

    private static let dragPrefix = "pulsedeck.cell:"

    var body: some View {
        ZStack {
            if let clip {
                ClipArtwork(clip: clip, thumbnail: thumbnail(clip))
                labels(clip)
            } else {
                Theme.well
                Image(systemName: "plus")
                    .font(Theme.ui(14, .semibold))
                    .foregroundStyle(hover || dropTargeted ? Theme.accent : Theme.textDim.opacity(0.4))
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: Theme.smallCorner, style: .continuous))
        .overlay { border }
        .overlay {
            if isPlaying { MeterView<PulseBorderNSView>(frames: model.audio.frames).padding(isSelected ? 2 : 0).allowsHitTesting(false) }
        }
        .brightness(hover && clip != nil ? 0.06 : 0)
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .opacity(pool.isExcludedWhileEditing ? 0.32 : 1)
        .overlay(alignment: .topLeading) { PoolBadge(mark: pool).padding(3) }
        .onTapGesture {
            if case .editing = pool, !pool.isDimOnly {
                model.toggleCellInAutoPool(ref)
                return
            }
            model.select(ref)
            if clip != nil { model.triggerCell(layer: ref.layer, column: ref.column) }
        }
        .rightClickMenu { menuItems() }
        .onDrag {
            guard clip != nil else { return NSItemProvider() }
            return NSItemProvider(object: "\(Self.dragPrefix)\(ref.layer):\(ref.column)" as NSString)
        }
        .onDrop(of: [.fileURL, .plainText], isTargeted: $dropTargeted) { providers in
            handleDrop(providers)
        }
        .task(id: clip?.content.mediaRef?.path) {
            guard let clip, let ref = clip.content.mediaRef else { thumb = nil; return }
            if let image = await ThumbnailCache.shared.thumbnail(for: clip.content) { thumb = (ref.path, image) }
        }
        .help(clip.map { c in
            let blurb = c.content.generator.map { " (\($0.blurb))" } ?? ""
            return "\(c.name)\(blurb) — click to trigger, drag to move, right-click for options"
        }
              ?? "Empty — drop videos/images here or right-click to add a generator")
    }

    private func thumbnail(_ clip: Clip) -> NSImage? {
        guard let ref = clip.content.mediaRef else { return nil }
        return thumb?.path == ref.path ? thumb?.image : ThumbnailCache.shared.cached(ref)
    }

    /// Magenta frame: playing. Cyan frame: selected (around the magenta one when both).
    @ViewBuilder private var border: some View {
        let shape = RoundedRectangle(cornerRadius: Theme.smallCorner, style: .continuous)
        if dropTargeted {
            shape.strokeBorder(Theme.accent, style: StrokeStyle(lineWidth: 2, dash: [5, 3]))
        } else if isPlaying {
            shape.inset(by: isSelected ? 2 : 0).strokeBorder(Theme.playing, lineWidth: 2.5)
        } else if isTriggerOrigin && clip != nil {
            shape.inset(by: isSelected ? 2 : 0).strokeBorder(Theme.playing, style: StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
        } else if isSelected {
            shape.strokeBorder(Theme.accent, lineWidth: 2)
        } else if clip == nil {
            shape.strokeBorder(Theme.stroke)
        }
        if isSelected && (isPlaying || isTriggerOrigin) {
            shape.strokeBorder(Theme.accent, lineWidth: 2)
        }
    }

    private func labels(_ clip: Clip) -> some View {
        GeometryReader { geo in
            // Small cells keep the artwork and the name (on two lines if needed).
            let small = geo.size.width < 72
            let name = Self.shortName(clip)
            VStack(spacing: 0) {
                if !small && !pool.isEditing {   // the pool tag takes the top edge while editing the pool
                    let light = clip.content.generator?.isLight == true
                    Text(Self.badge(clip))
                        .font(Theme.ui(10, .medium))
                        .lineLimit(1).fixedSize()
                        .foregroundStyle(light ? Theme.onAccent : Theme.text)
                        .padding(.horizontal, 5)
                        .frame(height: 15)
                        .background(RoundedRectangle(cornerRadius: Theme.innerCorner, style: .continuous)
                            .fill(light ? Theme.amber : Theme.background.opacity(0.75)))
                        .padding(5)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }
                Spacer(minLength: 0)
                // The name sits on a block of its own: near-black at rest, solid magenta while the clip plays.
                HStack(spacing: 4) {
                    if isPlaying && !small {
                        Image(systemName: "play.fill").font(Theme.ui(8, .semibold))
                    }
                    Text(name)
                        .font(Theme.ui(small ? 10 : 11.5, isPlaying ? .semibold : .medium))
                        .lineLimit(small && name.contains(" ") ? 2 : 1).minimumScaleFactor(0.8)
                        .lineSpacing(-2)
                    Spacer(minLength: 0)
                }
                .foregroundStyle(isPlaying ? Theme.onAccent : Theme.text)
                .padding(.horizontal, small ? 5 : 7)
                .padding(.top, 2)
                .padding(.bottom, isPlaying ? (isSelected ? 6 : 4) : 3)   // clears the frame
                .background(isPlaying ? Theme.playing : Theme.background.opacity(0.75))
            }
        }
        .allowsHitTesting(false)
    }

    /// Look clips are named "Look · Generator"; the column header already shows the look.
    nonisolated static func shortName(_ clip: Clip) -> String {
        if let r = clip.name.range(of: " · ") { return String(clip.name[r.upperBound...]) }
        return clip.name
    }

    static func badge(_ clip: Clip) -> String {
        switch clip.content {
        case .video: "Video"
        case .image: "Image"
        case .generator(let g): g.isLight ? "Light" : (g.isTechno ? "Techno" : (g.isGenre ? "Genre" : "Visual"))
        }
    }

    private func menuItems() -> [RCItem] {
        let model = self.model, ref = self.ref
        func gen(_ g: GeneratorKind) -> RCItem {
            .action(g.displayName, symbol: g.symbolName, help: g.blurb) { place(.generator(g)) }
        }
        var items: [RCItem] = []
        if let clip {
            items.append(.header(CellView.shortName(clip)))
            items.append(.action("Remove clip", symbol: "trash", destructive: true) {
                model.setCell(layer: ref.layer, column: ref.column, clip: nil)
            })
            items.append(.action("Trigger", symbol: "play.fill") { model.triggerCell(layer: ref.layer, column: ref.column) })
            items.append(.action("Duplicate to next empty cell", symbol: "plus.square.on.square") { model.duplicateClip(at: ref) })
            items.append(.action("Copy clip", symbol: "doc.on.doc") { model.copyClip(at: ref) })
            if let path = clip.content.mediaRef?.resolveURL() {
                items.append(.action("Show in Finder", symbol: "folder") { NSWorkspace.shared.activateFileViewerSelecting([path]) })
            }
            items.append(.separator)
        }
        if let copied = model.copiedClip {
            items.append(.action("Paste “\(CellView.shortName(copied))”", symbol: "doc.on.clipboard") { model.pasteClip(at: ref) })
            items.append(.separator)
        }
        let replace = clip == nil ? "" : "Replace with "
        items.append(.submenu("\(replace.isEmpty ? "Add" : "Replace with") generator", symbol: "sparkles",
                              [.header("Visuals")] + GeneratorKind.classicVisuals.map(gen)
                              + [.header("Genre")] + GeneratorKind.genre.map(gen)
                              + [.header("Techno")] + GeneratorKind.techno.map(gen)))
        items.append(.submenu("\(replace.isEmpty ? "Add" : "Replace with") light", symbol: "lightbulb",
                              GeneratorKind.lights.map(gen)))
        items.append(.action("\(replace.isEmpty ? "Add" : "Replace with") video or image…", symbol: "film") {
            model.chooseMediaFiles(for: ref)
        })
        items.append(.separator)
        items.append(.submenu("Apply Genre Look to column \(ref.slot + 1)", symbol: "wand.and.stars",
                              GenreLook.all.map { look in
                                  .action("\(look.name)  ·  \(Int(look.bpmMin))–\(Int(look.bpmMax)) BPM") {
                                      model.applyLook(look, toColumn: ref.column)
                                  }
                              }))
        return items
    }

    private func place(_ clip: Clip) {
        model.setCell(layer: ref.layer, column: ref.column, clip: clip)
        model.select(ref)
    }

    private func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        let model = self.model
        let ref = self.ref
        var handled = false
        var fileIndex = 0
        for p in providers {
            if p.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                let slot = ref.slot + fileIndex
                fileIndex += 1
                handled = true
                _ = p.loadObject(ofClass: URL.self) { url, _ in
                    guard let url, slot < Show.columnCount else { return }   // files past the end of the bank are left out
                    Task { @MainActor in model.dropFiles([url], at: CellRef(layer: ref.layer, bank: ref.bank, slot: slot)) }
                }
            } else if p.canLoadObject(ofClass: NSString.self) {
                handled = true
                _ = p.loadObject(ofClass: NSString.self) { obj, _ in
                    guard let s = obj as? NSString else { return }
                    let str = s as String
                    Task { @MainActor in
                        if let ids = LibraryPanel.ids(fromPayload: str) { model.placeLibraryItems(ids, at: ref); return }
                        guard str.hasPrefix(Self.dragPrefix) else { return }
                        let parts = str.dropFirst(Self.dragPrefix.count).split(separator: ":").compactMap { Int($0) }
                        guard parts.count == 2 else { return }
                        model.moveCell(from: CellRef(layer: parts[0], column: parts[1]), to: ref)
                    }
                }
            }
        }
        return handled
    }
}

// MARK: - Clip artwork

struct ClipArtwork: View {
    let clip: Clip
    let thumbnail: NSImage?

    var body: some View {
        switch clip.content {
        case .video, .image:
            ZStack {
                Theme.panelRaised
                if let thumbnail {
                    Color.clear
                        .overlay(Image(nsImage: thumbnail).resizable().interpolation(.medium).scaledToFill())
                        .clipped()
                } else {
                    Image(systemName: clip.content.isVideo ? "film" : "photo")
                        .font(Theme.ui(20, .medium))
                        .foregroundStyle(Theme.textFaint)
                }
            }
        case .generator(let g):
            GeneratorArtwork(kind: g, params: clip.params)
        }
    }
}

struct GeneratorArtwork: View {
    let kind: GeneratorKind
    let params: GeneratorParams

    var body: some View {
        GeometryReader { geo in
            let s = min(geo.size.width, geo.size.height)
            ZStack {
                if kind.isTechno {
                    TechnoTileArt(kind: kind, size: geo.size)
                } else if kind.isLight {
                    // Light fixtures: warm stage-light look with fixture bars.
                    LinearGradient(colors: [Color(red: 0.16, green: 0.10, blue: 0.02), Color(red: 0.05, green: 0.035, blue: 0.01)],
                                   startPoint: .top, endPoint: .bottom)
                    HStack(spacing: 2) {
                        ForEach(0..<6, id: \.self) { i in
                            Rectangle()
                                .fill(fixtureColor.opacity(i % 2 == 0 ? 0.45 : 0.18))
                        }
                    }
                    .padding(.horizontal, 4)
                    .padding(.vertical, geo.size.height * 0.18)
                    .blur(radius: 1.5)
                    RadialGradient(colors: [fixtureColor.opacity(0.55), .clear], center: .top,
                                   startRadius: 0, endRadius: geo.size.height)
                    Image(systemName: kind.symbolName)
                        .font(Theme.ui(s * 0.36, .bold))
                        .foregroundStyle(Theme.amber)
                        .shadow(color: Theme.amber.opacity(0.9), radius: 8)
                } else {
                    let sat = Double(min(max(params.saturation, 0), 1))
                    let lum = kind.artworkBrightness
                    LinearGradient(colors: [Theme.hue(params.hue1, s: 0.85 * sat, b: 0.55 * lum), Theme.hue(params.hue2, s: 0.9 * sat, b: 0.30 * lum)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing)
                    RadialGradient(colors: [Theme.hue(params.hue1, s: 0.6 * sat, b: lum).opacity(0.5 * lum), .clear], center: .center,
                                   startRadius: 0, endRadius: s * 0.8)
                    Image(systemName: kind.symbolName)
                        .font(Theme.ui(s * 0.38, .semibold))
                        .foregroundStyle(.white.opacity(0.88 * (0.4 + 0.6 * lum)))
                        .shadow(color: Theme.hue(params.hue1, s: 0.85 * sat).opacity(0.9), radius: 6)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
    }

    private var fixtureColor: Color {
        params.white ? Color(red: 1, green: 0.93, blue: 0.75) : Theme.hue(params.hue1)
    }
}

extension ClipContent {
    var isVideo: Bool { if case .video = self { return true }; return false }
}

/// Artwork that loads its own thumbnail (used outside the grid).
struct ClipThumbnail: View {
    let clip: Clip
    @State private var thumb: NSImage?

    var body: some View {
        ClipArtwork(clip: clip, thumbnail: thumb)
            .task(id: clip.content.mediaRef?.path) {
                guard clip.content.mediaRef != nil else { thumb = nil; return }
                thumb = await ThumbnailCache.shared.thumbnail(for: clip.content)
            }
    }
}

// MARK: - Auto VJ pool marks

/// How a cell/column shows its Auto VJ pool membership.
enum PoolMark: Equatable {
    case none
    /// Pool editing: clicking toggles membership.
    case editing(Bool)
    /// Auto VJ is on: subtle marker on members.
    case marked(Bool)
    /// Columns-mode editing seen on a cell: dim with the column, clicks behave normally.
    case editingDimOnly(Bool)

    var dimOnly: PoolMark {
        if case .editing(let v) = self { return .editingDimOnly(v) }
        return self
    }
    var isEditing: Bool { if case .editing = self { return true }; return false }
    var isDimOnly: Bool { if case .editingDimOnly = self { return true }; return false }
    var isExcludedWhileEditing: Bool {
        switch self {
        case .editing(false), .editingDimOnly(false): true
        default: false
        }
    }
}

struct PoolBadge: View {
    let mark: PoolMark
    /// Just the tick, where the word would cover something.
    var compact = false
    var body: some View {
        switch mark {
        case .editing(true):
            HStack(spacing: 3) {
                Image(systemName: "checkmark").font(Theme.ui(8, .semibold))
                if !compact { Text("Auto").font(Theme.ui(10, .semibold)) }
            }
            .foregroundStyle(Theme.onAccent)
            .padding(.horizontal, compact ? 3 : 5)
            .frame(height: 15)
            .background(RoundedRectangle(cornerRadius: Theme.innerCorner, style: .continuous).fill(Theme.accent))
            .allowsHitTesting(false)
        case .editing(false):
            Image(systemName: "circle").font(Theme.ui(10, .semibold)).foregroundStyle(Theme.text)
                .allowsHitTesting(false)
        case .marked(true):
            Circle().fill(Theme.accent).frame(width: 7, height: 7)
                .padding(2)
                .background(Circle().fill(Theme.background))
                .allowsHitTesting(false)
                .help("In the Auto VJ pool")
        default:
            EmptyView()
        }
    }
}

/// Monochrome tile art for the techno toolkit: black field, white dot/line motif.
struct TechnoTileArt: View {
    let kind: GeneratorKind
    let size: CGSize

    var body: some View {
        let s = min(size.width, size.height)
        ZStack {
            Color(white: 0.04)
            Canvas { ctx, sz in
                let white = Color.white
                switch kind {
                case .dotMatrix:
                    let step: CGFloat = max(5, sz.height / 9)
                    var y = step / 2
                    var row = 0
                    while y < sz.height {
                        var x = step / 2
                        var col = 0
                        while x < sz.width {
                            let on = (row * 7 + col * 3) % 5 != 0
                            let r: CGFloat = on ? step * 0.28 : step * 0.12
                            ctx.fill(Path(ellipseIn: CGRect(x: x - r, y: y - r, width: 2 * r, height: 2 * r)),
                                     with: .color(white.opacity(on ? 0.55 : 0.18)))
                            x += step; col += 1
                        }
                        y += step; row += 1
                    }
                case .slashBars:
                    var p = Path()
                    let n = 7
                    for i in 0..<n {
                        let x = sz.width * CGFloat(i) / CGFloat(n - 1)
                        p.move(to: CGPoint(x: x - sz.height * 0.6, y: sz.height)); p.addLine(to: CGPoint(x: x, y: 0))
                    }
                    ctx.stroke(p, with: .color(white.opacity(0.35)), lineWidth: max(2, sz.width / 28))
                case .wireframe:
                    var p = Path()
                    let c = CGPoint(x: sz.width / 2, y: sz.height / 2), r = sz.height * 0.34
                    let pts = (0..<6).map { i -> CGPoint in
                        let a = Double(i) * .pi / 3 + .pi / 6
                        return CGPoint(x: c.x + r * cos(a), y: c.y + r * sin(a))
                    }
                    p.addLines(pts + [pts[0]])
                    for q in pts.enumerated() where q.offset % 2 == 0 { p.move(to: c); p.addLine(to: q.element) }
                    ctx.stroke(p, with: .color(white.opacity(0.35)), lineWidth: 1)
                case .boxTunnel:
                    let c = CGPoint(x: sz.width / 2, y: sz.height / 2)
                    for i in 0..<6 {
                        let r = sz.height * 0.06 * pow(1.55, CGFloat(i))
                        let rect = CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r)
                        ctx.stroke(Path(rect), with: .color(white.opacity(0.3)), lineWidth: max(1, r / 14))
                    }
                case .moire:
                    let c1 = CGPoint(x: sz.width * 0.42, y: sz.height / 2), c2 = CGPoint(x: sz.width * 0.58, y: sz.height / 2)
                    for c in [c1, c2] {
                        var p = Path()
                        var r: CGFloat = 3
                        while r < sz.width * 0.7 {
                            p.addEllipse(in: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r)); r += 4
                        }
                        ctx.stroke(p, with: .color(white.opacity(0.22)), lineWidth: 1.2)
                    }
                case .barcode:
                    var x: CGFloat = 4
                    var i = 0
                    while x < sz.width - 4 {
                        let w = CGFloat([1, 3, 1, 2, 4, 1, 2][i % 7])
                        if i % 3 != 2 {
                            ctx.fill(Path(CGRect(x: x, y: sz.height * 0.18, width: w, height: sz.height * 0.64)),
                                     with: .color(white.opacity(0.4)))
                        }
                        x += w + 2; i += 1
                    }
                case .opWaves:
                    for k in 0..<12 {
                        var p = Path()
                        let y0 = sz.height * (CGFloat(k) + 0.5) / 12
                        for j in 0...24 {
                            let x = sz.width * CGFloat(j) / 24
                            let dx = (x - sz.width * 0.55) / (sz.width * 0.25)
                            let y = y0 - sz.height * 0.12 * exp(-dx * dx)
                            if j == 0 { p.move(to: CGPoint(x: x, y: y)) } else { p.addLine(to: CGPoint(x: x, y: y)) }
                        }
                        ctx.stroke(p, with: .color(white.opacity(0.3)), lineWidth: max(1, sz.height / 40))
                    }
                case .crossGrid:
                    let step: CGFloat = max(10, sz.height / 4)
                    var y = step / 2
                    var row = 0
                    while y < sz.height {
                        var x = step / 2
                        var col = 0
                        while x < sz.width {
                            let l = step * 0.3
                            var p = Path()
                            if (row + col) % 2 == 0 {
                                p.move(to: CGPoint(x: x - l, y: y)); p.addLine(to: CGPoint(x: x + l, y: y))
                                p.move(to: CGPoint(x: x, y: y - l)); p.addLine(to: CGPoint(x: x, y: y + l))
                            } else {
                                let d = l * 0.7
                                p.move(to: CGPoint(x: x - d, y: y - d)); p.addLine(to: CGPoint(x: x + d, y: y + d))
                                p.move(to: CGPoint(x: x - d, y: y + d)); p.addLine(to: CGPoint(x: x + d, y: y - d))
                            }
                            ctx.stroke(p, with: .color(white.opacity(0.35)), lineWidth: 1.5)
                            x += step; col += 1
                        }
                        y += step; row += 1
                    }
                default:   // scribbleSphere
                    var p = Path()
                    let c = CGPoint(x: sz.width / 2, y: sz.height / 2), r = sz.height * 0.36
                    for i in 0..<9 {
                        let k = CGFloat(i) / 9
                        p.addEllipse(in: CGRect(x: c.x - r, y: c.y - r * (0.2 + k * 0.8), width: 2 * r, height: 2 * r * (0.2 + k * 0.8)))
                    }
                    ctx.stroke(p, with: .color(white.opacity(0.22)), lineWidth: 0.8)
                    for i in 0..<14 {
                        let x = CGFloat((i * 37) % 100) / 100 * sz.width, y = CGFloat((i * 61) % 100) / 100 * sz.height
                        ctx.fill(Path(ellipseIn: CGRect(x: x, y: y, width: 1.5, height: 1.5)), with: .color(white.opacity(0.5)))
                    }
                }
            }
            Image(systemName: kind.symbolName)
                .font(Theme.ui(s * 0.34, .bold))
                .foregroundStyle(.white)
                .shadow(color: .black, radius: 4)
        }
    }
}
