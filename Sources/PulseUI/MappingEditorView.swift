import SwiftUI
import PulseCore

/// What replaces the centre and right columns while `stageEditorOpen`: the stage map, or one output's mapping.
struct StageAreaView: View {
    let model: AppModel

    var body: some View {
        if let screen = model.mappingScreen {
            MappingEditorView(model: model, screen: screen)
        } else {
            StageEditorView(model: model)
        }
    }
}

/// The way in, on an output's card.
struct MappingRow: View {
    let model: AppModel
    let screen: ScreenConfig
    var labelWidth: CGFloat = 70

    var body: some View {
        let count = screen.projection?.surfaces.count ?? 0
        FieldRow(label: "Mapping", labelWidth: labelWidth) {
            if count > 0 {
                ChipToggle(title: screen.activeProjection != nil ? "On" : "Off", isOn: Binding(
                    get: { screen.projection?.enabled ?? false },
                    set: { on in model.updateScreen(id: screen.id) { $0.projection?.enabled = on } }), minWidth: 44)
            }
            Text(count == 0 ? "None" : "\(count) surface\(count == 1 ? "" : "s")")
                .font(Theme.caption).foregroundStyle(Theme.textDim).lineLimit(1)
            Spacer(minLength: 0)
            Button("Edit mapping…") { model.openMappingEditor(screenID: screen.id) }
                .buttonStyle(ChipButtonStyle(height: 24))
                .help("Fit the picture onto real objects: corners, curves, masks and projector blending")
        }
    }
}

/// Fits one output's picture onto real surfaces.
struct MappingEditorView: View {
    let model: AppModel
    let screen: ScreenConfig
    @State private var showPreview = true

    var body: some View {
        VStack(spacing: 10) {
            header
            HStack(alignment: .top, spacing: 10) {
                canvas
                ScrollView(.vertical) {
                    MappingSidebar(model: model, screen: screen, showPreview: $showPreview).padding(.bottom, 8)
                }
                .frame(width: 340)
            }
        }
    }

    private var canvas: some View {
        let shape = RoundedRectangle(cornerRadius: Theme.corner, style: .continuous)
        return MappingCanvas(model: model, screen: screen, showPreview: showPreview)
            .background(shape.fill(Theme.well))
            .clipShape(shape)
            .overlay {
                if screen.projection == nil {
                    VStack(spacing: 10) {
                        Text("No surfaces on this output yet").font(Theme.ui(14, .semibold)).foregroundStyle(Theme.text)
                        Text("The first one fills the output, so nothing changes until you move it.")
                            .font(Theme.ui(12)).foregroundStyle(Theme.textBody)
                        Button { model.addMappingSurface() } label: { Label("Add surface", systemImage: "plus") }
                            .buttonStyle(ChipButtonStyle(isOn: true, height: 28))
                    }
                    .padding(16)
                    .background(RoundedRectangle(cornerRadius: Theme.corner, style: .continuous).fill(Theme.panel))
                }
            }
    }

    private var header: some View {
        HStack(spacing: 10) {
            Text("Projection mapping").font(Theme.display(16)).foregroundStyle(Theme.text).fixedSize()
                .accessibilityAddTraits(.isHeader)
            DarkMenu(title: "\(model.screenNumber(screen.id) ?? 0)  \(screen.name)", systemImage: "display") {
                ForEach(model.show.screens) { s in
                    Button("\(model.screenNumber(s.id) ?? 0)  \(s.name)") { model.openMappingEditor(screenID: s.id) }
                }
            }
            if screen.isLive { Badge(text: "Live", color: Theme.hot, dot: true) }
            if model.show.fx.blackout { Badge(text: "Blackout on", color: Theme.amber) }
            Spacer(minLength: 4)
            ViewThatFits(in: .horizontal) {
                buttons.labelStyle(.titleAndIcon)
                buttons.labelStyle(.iconOnly)
            }
            Button { model.closeMappingEditor() } label: { Label("Done", systemImage: "checkmark") }
                .buttonStyle(ChipButtonStyle(isOn: true, minWidth: 80, height: 28))
                .keyboardShortcut(.cancelAction)
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: Theme.corner, style: .continuous).fill(Theme.panel))
    }

    private var buttons: some View {
        let outline = model.mappingEditor?.showsOutline ?? false, pattern = model.mappingEditor?.showsPattern ?? false
        return HStack(spacing: 10) {
            Button { model.undoMapping() } label: { Label("Undo", systemImage: "arrow.uturn.backward") }
                .buttonStyle(ChipButtonStyle(height: 28)).disabled(!model.canUndoMapping).help("Undo (⌘Z)")
            Button { model.redoMapping() } label: { Label("Redo", systemImage: "arrow.uturn.forward") }
                .buttonStyle(ChipButtonStyle(height: 28)).disabled(!model.canRedoMapping).help("Redo (⇧⌘Z)")
            Button { model.mappingEditor?.showsOutline = !outline } label: { Label("Show on output", systemImage: "scope") }
                .buttonStyle(ChipButtonStyle(color: Theme.hot, isOn: outline, height: 28))
                .help("Draw the selected surface and its points on the real output, so you can line them up from there")
                .accessibilityAddTraits(outline ? .isSelected : [])
            Button { model.mappingEditor?.showsPattern = !pattern } label: { Label("Test pattern", systemImage: "viewfinder") }
                .buttonStyle(ChipButtonStyle(color: Theme.amber, isOn: pattern, height: 28))
                .help("Show the test pattern through this mapping instead of the show")
                .accessibilityAddTraits(pattern ? .isSelected : [])
        }
    }
}

// MARK: - Sidebar

private struct MappingSidebar: View {
    let model: AppModel
    let screen: ScreenConfig
    @Binding var showPreview: Bool

    private var surfaces: [MappingSurface] { screen.projection?.surfaces ?? [] }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            surfacesPanel
            if let s = model.mappingSurface {
                sourcePanel(s)
                shapePanel(s)
                masksPanel(s)
                blendPanel(s)
            }
            Text("Drag a point or a surface. Corners snap to the output and to other surfaces (hold ⌘ to stop that). Arrow keys move the selection by one pixel (hold ⇧ for 10), Tab selects the next point. Double-click a mask's edge to add a point, Delete removes it.")
                .font(Theme.caption).foregroundStyle(Theme.textDim)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: Surfaces

    private var surfacesPanel: some View {
        Panel("Surfaces", systemImage: "square.on.square") {
            Button { model.addMappingSurface() } label: { Label("Add", systemImage: "plus") }
                .buttonStyle(ChipButtonStyle(isOn: true)).disabled(surfaces.count >= ProjectionMapping.maxSurfaces)
        } content: {
            VStack(alignment: .leading, spacing: 8) {
                if !surfaces.isEmpty {
                    SwitchRow(title: "Use the mapping on this output", isOn: Binding(
                        get: { screen.projection?.enabled ?? false }, set: { on in model.editMapping { $0.enabled = on } }))
                    if !screen.enabled { Text("This output is off.").font(Theme.caption).foregroundStyle(Theme.textDim) }
                    VStack(spacing: 4) {
                        // Front first, like layers in a list.
                        ForEach(Array(surfaces.enumerated().reversed()), id: \.element.id) { i, s in row(s, number: i + 1) }
                    }
                }
                if let s = model.mappingSurface {
                    FieldRow(label: "Name", labelWidth: 52) {
                        TextField("Name", text: model.surfaceBinding(\.name, "name \(s.id)", fallback: "")).darkField()
                    }
                    HStack(spacing: 6) {
                        Button("Forward") { model.moveMappingSurface(s.id, by: 1) }
                            .buttonStyle(ChipButtonStyle(height: 24, fill: true)).disabled(surfaces.last?.id == s.id)
                        Button("Back") { model.moveMappingSurface(s.id, by: -1) }
                            .buttonStyle(ChipButtonStyle(height: 24, fill: true)).disabled(surfaces.first?.id == s.id)
                        Button("Duplicate") { model.duplicateMappingSurface(s.id) }
                            .buttonStyle(ChipButtonStyle(height: 24, fill: true)).disabled(surfaces.count >= ProjectionMapping.maxSurfaces)
                        Button("Remove") { model.removeMappingSurface(s.id) }
                            .buttonStyle(ChipButtonStyle(color: Theme.red, height: 24, fill: true))
                    }
                }
                SwitchRow(title: "Show the picture in the editor", isOn: $showPreview)
            }
        }
    }

    private func row(_ s: MappingSurface, number: Int) -> some View {
        let selected = model.mappingEditor?.surface == s.id
        return HStack(spacing: 8) {
            Button { model.editSurface(s.id) { $0.enabled.toggle() } } label: { Image(systemName: "power") }
                .buttonStyle(ChipButtonStyle(isOn: s.enabled, minWidth: 32, height: 24))
                .accessibilityLabel(s.enabled ? "Surface on" : "Surface off")
            Text(verbatim: "\(number)  \(s.name)").font(Theme.ui(12, .semibold)).foregroundStyle(s.enabled ? Theme.text : Theme.textDim).lineLimit(1)
            Spacer(minLength: 4)
            Text(sourceName(s)).font(Theme.ui(11, .medium)).foregroundStyle(Theme.textDim).lineLimit(1)
        }
        .padding(.horizontal, 8).padding(.vertical, 5)
        .background(RoundedRectangle(cornerRadius: Theme.smallCorner, style: .continuous).fill(selected ? Theme.control : Color.clear))
        .contentShape(Rectangle())
        .onTapGesture { model.selectMapping(surface: s.id) }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func sourceName(_ s: MappingSurface) -> String {
        switch s.source {
        case .output: return "This output"
        case .stage: return "Stage"
        case .layers:
            let names = model.show.layers.indices.filter { s.layerIDs.contains(model.show.layers[$0].id) }.map { "L\($0 + 1)" }
            return names.isEmpty ? "No layers" : names.joined(separator: " ")
        }
    }

    // MARK: Picture

    private func sourcePanel(_ s: MappingSurface) -> some View {
        Panel("Picture on \(s.name)", systemImage: "photo", tone: .accent) {
            VStack(alignment: .leading, spacing: 8) {
                PillPicker(options: [(SurfaceSource.output, "This output"), (.stage, "Whole stage"), (.layers, "Layers")],
                           selection: model.surfaceBinding(\.source, "source", fallback: .output))
                switch s.source {
                case .output:
                    note("The picture this output shows without mapping.")
                case .stage:
                    note(model.show.stage.enabled ? "The whole stage canvas. Crop it to the part this surface shows."
                                                  : "The stage is off, so this shows the output's own picture.")
                case .layers:
                    LayerChips(count: model.show.layers.count, isOn: { i in
                        model.show.layers.indices.contains(i) && s.layerIDs.contains(model.show.layers[i].id)
                    }) { i, on in
                        guard model.show.layers.indices.contains(i) else { return }
                        let id = model.show.layers[i].id
                        model.editSurface(s.id) { t in
                            t.layerIDs.removeAll { $0 == id }
                            if on { t.layerIDs.append(id) }
                        }
                    }
                    note("Only these layers, with the master effects. Every different choice is one more picture to render.")
                }
                HStack(spacing: 6) {
                    cropSlider("Left", \.crop.x, 0...(1 - CropRect.minSize), 0)
                    cropSlider("Width", \.crop.width, CropRect.minSize...1, 1)
                }
                HStack(spacing: 6) {
                    cropSlider("Top", \.crop.y, 0...(1 - CropRect.minSize), 0)
                    cropSlider("Height", \.crop.height, CropRect.minSize...1, 1)
                }
                Button("Use the whole picture") { model.editSurface(s.id) { $0.crop = CropRect() } }
                    .buttonStyle(ChipButtonStyle(height: 24)).disabled(s.crop.isFull)
            }
        }
    }

    private func cropSlider(_ label: String, _ kp: WritableKeyPath<MappingSurface, Double>, _ range: ClosedRange<Double>, _ initial: Double) -> some View {
        BarSlider(label, value: model.surfaceBinding(kp, "crop \(label)", fallback: initial), range: range, defaultValue: initial,
                  format: BarSlider.percent)
    }

    private func note(_ text: String) -> some View {
        Text(text).font(Theme.caption).foregroundStyle(Theme.textDim).fixedSize(horizontal: false, vertical: true)
    }

    // MARK: Shape

    private func shapePanel(_ s: MappingSurface) -> some View {
        Panel("Shape", systemImage: "skew") {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 10) {
                    Stepper(value: gridSize(s, columns: true), in: WarpMesh.sizes) {
                        Text("\(s.mesh.columns) columns").font(Theme.label)
                    }
                    Stepper(value: gridSize(s, columns: false), in: WarpMesh.sizes) {
                        Text("\(s.mesh.rows) rows").font(Theme.label)
                    }
                }
                note(s.mesh.columns == 2 && s.mesh.rows == 2 ? "Four corners for a flat surface. Add columns or rows to bend it over a curve."
                                                             : "Place the corners first, then bend with the points between them.")
                if let h = model.mappingEditor?.handle {
                    FieldRow(label: "Point", labelWidth: 52) {
                        coordinate("X", h, vertical: false)
                        coordinate("Y", h, vertical: true)
                    }
                }
                HStack(spacing: 6) {
                    Button("Straighten") { model.editSurface(s.id) { $0.mesh = WarpMesh(columns: $0.mesh.columns, rows: $0.mesh.rows) } }
                        .buttonStyle(ChipButtonStyle(height: 24, fill: true)).disabled(s.mesh.isFlat)
                        .help("Take the curve out and keep the corners")
                    Button("Fill the output") { model.editSurface(s.id) { $0.corners = PinQuad.full } }
                        .buttonStyle(ChipButtonStyle(height: 24, fill: true)).disabled(s.corners == PinQuad.full)
                        .help("Put the corners back in the corners of the output")
                    Button("Reset") { model.editSurface(s.id) { $0.corners = PinQuad.full; $0.mesh = WarpMesh() } }
                        .buttonStyle(ChipButtonStyle(height: 24, fill: true)).disabled(s.corners == PinQuad.full && s.mesh == WarpMesh())
                }
            }
        }
    }

    private func gridSize(_ s: MappingSurface, columns: Bool) -> Binding<Int> {
        Binding(get: { columns ? s.mesh.columns : s.mesh.rows },
                set: { n in model.editSurface(s.id, group: "grid") { t in
                    t.mesh = t.mesh.resized(columns: columns ? n : t.mesh.columns, rows: columns ? t.mesh.rows : n)
                } })
    }

    /// The selected point in output pixels.
    private func coordinate(_ label: String, _ h: MappingHandle, vertical: Bool) -> some View {
        let px = screen.contentPixelSize, side = Double(max(vertical ? px.height : px.width, 1))
        return HStack(spacing: 5) {
            Text(label).font(Theme.label).foregroundStyle(Theme.textDim)
            TextField(label, value: Binding<Double>(
                get: { model.mappingSurface?.position(of: h).map { Double(vertical ? $0.y : $0.x) * side } ?? 0 },
                set: { v in
                    guard v.isFinite, var p = model.mappingSurface?.position(of: h) else { return }
                    // The field also reports its unchanged, rounded value when it loses focus.
                    guard abs(Double(vertical ? p.y : p.x) * side - v) > 0.051 else { return }
                    if vertical { p.y = v / side } else { p.x = v / side }
                    model.editSurface { $0.move(h, to: p) }
                }), format: .number.precision(.fractionLength(0...1)).grouping(.never))
                .darkField()
        }
    }

    // MARK: Masks

    private func masksPanel(_ s: MappingSurface) -> some View {
        Panel("Masks", systemImage: "scissors") {
            HStack(spacing: 6) {
                Button { model.addMappingMask(ellipse: false) } label: { Label("Rectangle", systemImage: "plus") }.buttonStyle(ChipButtonStyle(height: 24))
                Button { model.addMappingMask(ellipse: true) } label: { Label("Circle", systemImage: "plus") }.buttonStyle(ChipButtonStyle(height: 24))
            }
            .disabled(s.masks.count >= MappingSurface.maxMasks)
        } content: {
            VStack(alignment: .leading, spacing: 8) {
                if s.masks.isEmpty { note("Cut the picture to a shape. Masks stay with the surface when you move it.") }
                ForEach(Array(s.masks.enumerated()), id: \.element.id) { i, m in maskRow(m, number: i + 1) }
                if let m = model.mappingMask {
                    BarSlider("Soft edge", value: model.maskBinding(m.id, \.softness, "soft", fallback: 0), range: 0...MappingMask.maxSoftness,
                              defaultValue: 0, format: BarSlider.percent)
                    Text(verbatim: "\(m.points.count) of \(MappingMask.maxPoints) points").font(Theme.caption).foregroundStyle(Theme.textDim)
                }
            }
        }
    }

    private func maskRow(_ m: MappingMask, number: Int) -> some View {
        let selected = model.mappingEditor?.mask == m.id
        return HStack(spacing: 8) {
            Button { model.editMask(m.id) { $0.enabled.toggle() } } label: { Image(systemName: "power") }
                .buttonStyle(ChipButtonStyle(isOn: m.enabled, minWidth: 32, height: 24))
                .accessibilityLabel(m.enabled ? "Mask on" : "Mask off")
            Button("Mask \(number)") { model.selectMapping(surface: model.mappingEditor?.surface, mask: selected ? nil : m.id) }
                .buttonStyle(ChipButtonStyle(isOn: selected, height: 24))
                .help("Edit this mask's points on the canvas")
                .accessibilityAddTraits(selected ? .isSelected : [])
            PillPicker(options: [(MaskMode.add, "Keep inside"), (.subtract, "Cut out")],
                       selection: model.maskBinding(m.id, \.mode, "mode", fallback: .add), color: Theme.soft)
            Button { model.editSurface { $0.masks.removeAll { $0.id == m.id } } } label: { Image(systemName: "trash") }
                .buttonStyle(ChipButtonStyle(color: Theme.red, height: 24)).accessibilityLabel("Remove mask \(number)")
        }
    }

    // MARK: Edge blend

    @ViewBuilder private func blendPanel(_ s: MappingSurface) -> some View {
        let overlap = EdgeBlend.stageOverlap(of: screen.id, in: model.show) != nil
        Panel("Edge blend", systemImage: "rectangle.lefthalf.inset.filled") {
            if screen.supportsEdgeBlend {
                VStack(alignment: .leading, spacing: 8) {
                    note("Where two projectors overlap, fade both so the picture stays even. Set the width of the overlap on the side they share.")
                    HStack(spacing: 6) {
                        blendSlider("Left", \.blend.left)
                        blendSlider("Right", \.blend.right)
                    }
                    HStack(spacing: 6) {
                        blendSlider("Top", \.blend.top)
                        blendSlider("Bottom", \.blend.bottom)
                    }
                    Button("Use the overlap on the stage") { model.matchStageOverlap() }
                        .buttonStyle(ChipButtonStyle(height: 24)).disabled(!overlap)
                        .help(overlap ? "Take the widths from where the screens overlap on the stage map. For a surface that shows this output's whole picture"
                                      : "Overlap this screen with its neighbour on the stage map first")
                    if s.blend.isActive {
                        HStack(spacing: 6) {
                            BarSlider("Curve", value: model.surfaceBinding(\.blend.curve, "curve", fallback: 2), range: EdgeBlend.curveRange, defaultValue: 2)
                            BarSlider("Gamma", value: model.surfaceBinding(\.blend.gamma, "gamma", fallback: 2.2), range: EdgeBlend.gammaRange, defaultValue: 2.2)
                        }
                        BarSlider("Black level", value: model.surfaceBinding(\.blend.blackLevel, "black", fallback: 0), range: 0...EdgeBlend.maxBlackLevel,
                                  defaultValue: 0, format: { String(format: "%.1f%%", $0 * 100) })
                    }
                    SubHeader(title: "Match two projectors")
                    PillPicker(options: [(BlendHelper.off, "Off"), (.lines, "Lines"), (.gray, "Gray"), (.black, "Black")],
                               selection: model.alignmentBinding(\.helper, fallback: .off), color: Theme.amber, off: .off)
                    note(helperText)
                }
            } else {
                note("Edge blending is for one projector per output. Turn the video wall off to use it.")
            }
        }
    }

    private var helperText: String {
        switch model.mappingEditor?.helper ?? .off {
        case .off: "Shows a helper picture on every output with an edge blend, until you turn it off or leave the editor."
        case .lines: "Move the surfaces until the lines of both projectors lie on each other."
        case .gray: "Change gamma, then curve, until the overlap is as bright as the rest."
        case .black: "In a dark room, raise the black level until the overlap no longer stands out."
        }
    }

    private func blendSlider(_ label: String, _ kp: WritableKeyPath<MappingSurface, Double>) -> some View {
        BarSlider(label, value: model.surfaceBinding(kp, "blend \(label)", fallback: 0), range: 0...EdgeBlend.maxWidth, defaultValue: 0,
                  format: { String(format: "%.1f%%", $0 * 100) })
    }
}
