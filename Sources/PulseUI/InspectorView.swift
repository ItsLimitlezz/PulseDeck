import SwiftUI
import PulseCore

/// Clip + layer inspector shown under the grid.
struct InspectorView: View {
    let model: AppModel
    var axis: Axis = .horizontal

    var body: some View {
        GeometryReader { geo in
            let layout = axis == .horizontal ? AnyLayout(HStackLayout(alignment: .top, spacing: 10)) : AnyLayout(VStackLayout(spacing: 10))
            layout {
                ClipInspector(model: model)
                    .frame(maxWidth: .infinity)
                LayerInspector(model: model, index: model.selectedLayer)
                    .frame(width: axis == .horizontal ? min(330, geo.size.width * 0.42) : nil,
                           height: axis == .vertical ? min(360, geo.size.height * 0.45) : nil)
            }
        }
    }
}

// MARK: - Clip inspector

private struct ClipInspector: View {
    let model: AppModel

    var body: some View {
        let ref = model.selectedCell
        let clip = ref.flatMap { model.clip(at: $0) }
        Panel(clip.map { "Clip · \($0.name)" } ?? "Clip", systemImage: "square.on.square") {
            if let ref {
                Text((model.show.banks.count > 1 ? "\(model.show.banks[model.show.visibleBank].name) · " : "") + "L\(ref.layer + 1) · \(ref.slot + 1)")
                    .font(Theme.ui(10, .bold).monospacedDigit())
                    .foregroundStyle(Theme.textFaint)
            }
        } content: {
            if let ref, let clip {
                ScrollView(.vertical) {
                    ClipEditor(model: model, ref: ref, clip: clip)
                        .padding(.trailing, 4)
                }
                .scrollIndicators(.automatic)
            } else if let ref {
                ScrollView(.vertical) {
                    EmptyCellEditor(model: model, ref: ref)
                        .padding(.trailing, 4)
                }
                .scrollIndicators(.automatic)
            } else {
                placeholder
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private var placeholder: some View {
        Text("Select a cell to edit it.")
            .font(Theme.ui(12)).foregroundStyle(Theme.textFaint)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct EmptyCellEditor: View {
    let model: AppModel
    let ref: CellRef

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Empty cell — drop videos or images from Finder, or add a generator:")
                .font(Theme.ui(12)).foregroundStyle(Theme.textDim)
                .fixedSize(horizontal: false, vertical: true)
            SubHeader(title: "Visual generators")
            chips(GeneratorKind.classicVisuals, color: Theme.accent)
            SubHeader(title: "Genre generators")
            chips(GeneratorKind.genre, color: Theme.soft)
            SubHeader(title: "Techno (monochrome)")
            chips(GeneratorKind.techno, color: .white)
            SubHeader(title: "Lights")
            chips(GeneratorKind.lights, color: Theme.amber)
            Button { model.chooseMediaFiles(for: ref) } label: { Label("Add video or image…", systemImage: "film") }
                .buttonStyle(ChipButtonStyle())
            Spacer(minLength: 0)
        }
    }

    private func chips(_ kinds: [GeneratorKind], color: Color) -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 104), spacing: 6)], alignment: .leading, spacing: 6) {
            ForEach(kinds) { g in
                Button {
                    model.setCell(layer: ref.layer, column: ref.column, clip: .generator(g))
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: g.symbolName).foregroundStyle(color)
                        Text(g.displayName).lineLimit(1).minimumScaleFactor(0.75)
                        Spacer(minLength: 0)
                    }
                }
                .buttonStyle(ChipButtonStyle(fill: true))
                .help(g.blurb)
            }
        }
    }
}

private struct ClipEditor: View {
    let model: AppModel
    let ref: CellRef
    let clip: Clip

    var body: some View {
        let isLight = clip.content.generator?.isLight == true
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                ClipThumbnail(clip: clip)
                    .frame(width: 80, height: 45)
                    .clipShape(RoundedRectangle(cornerRadius: Theme.smallCorner))
                VStack(alignment: .leading, spacing: 4) {
                    TextField("Name", text: model.clipBinding(ref, \.name, fallback: ""))
                        .darkField()
                    Text(kindLabel)
                        .font(Theme.ui(10.5, .semibold))
                        .foregroundStyle(isLight ? Theme.amber : Theme.textDim)
                        .lineLimit(1).truncationMode(.middle)
                }
                Button { model.triggerCell(layer: ref.layer, column: ref.column) } label: {
                    Label("Trigger", systemImage: "play.fill")
                }
                .buttonStyle(ChipButtonStyle(color: Theme.accent, isOn: true, height: 28))
                Button { model.setCell(layer: ref.layer, column: ref.column, clip: nil) } label: {
                    Image(systemName: "trash")
                }
                .buttonStyle(ChipButtonStyle(color: Theme.hot, isOn: false, height: 28))
                .help("Remove this clip from the cell (Delete key)")
            }

            switch clip.content {
            case .video:
                mediaControls(video: true)
            case .image:
                mediaControls(video: false)
            case .generator(let g) where g.isLight:
                // Two columns when the inspector is wide, stacked otherwise.
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .top, spacing: 16) {
                        VStack(alignment: .leading, spacing: 8) { generatorControls(g) }
                            .frame(minWidth: 380)
                        VStack(alignment: .leading, spacing: 8) { lightControls }
                            .frame(minWidth: 440)
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        generatorControls(g)
                        lightControls
                    }
                }
            case .generator(let g):
                generatorControls(g)
            }
        }
    }

    private var kindLabel: String {
        switch clip.content {
        case .video(let m): "Video · \(m.path)"
        case .image(let m): "Image · \(m.path)"
        case .generator(let g): g.isLight ? "Light fixture · \(g.displayName)" : "Generator · \(g.displayName)"
        }
    }

    private static let beatJumps: [(Int, String)] = [(0, "Off"), (1, "1"), (2, "2"), (4, "4"), (8, "8"), (16, "16")]

    @ViewBuilder private func mediaControls(video: Bool) -> some View {
        if video {
            BarSlider("Speed", value: model.clipBinding(ref, \.speed, fallback: 1), range: 0.1...4, defaultValue: 1,
                      format: { String(format: "%.2f×", $0) })
            LabeledPills(label: "Beat jump", options: Self.beatJumps, selection: model.clipBinding(ref, \.beatJumpBeats, fallback: 0),
                         color: Theme.hot)
        }
        LabeledPills(label: "Fit", options: [(FitMode?.none, "Screen")] + FitMode.allCases.map { (Optional($0), $0.rawValue.capitalized) },
                     selection: model.clipBinding(ref, \.fitOverride, fallback: nil))
    }

    @ViewBuilder private func generatorControls(_ g: GeneratorKind) -> some View {
        SubHeader(title: g.isLight ? "Colour" : "Generator")
        let sat = model.show.layers.indices.contains(ref.layer) && model.show.layers[ref.layer].cells.indices.contains(ref.column)
            ? (model.show.layers[ref.layer].cells[ref.column]?.params.saturation ?? 1) : 1
        HueBar(label: "HUE 1", hue: model.clipBinding(ref, \.params.hue1, fallback: 0), saturation: sat)
        HueBar(label: "HUE 2", hue: model.clipBinding(ref, \.params.hue2, fallback: 0), saturation: sat)
        HStack(spacing: 8) {
            BarSlider("Speed", value: model.clipBinding(ref, \.params.speed, fallback: 1), range: 0...4, defaultValue: 1,
                      format: { String(format: "%.2f×", $0) })
            BarSlider("Intensity", value: model.clipBinding(ref, \.params.intensity, fallback: 1), range: 0...1,
                      defaultValue: 1, format: BarSlider.percent)
        }
        BarSlider("Saturation", value: model.clipBinding(ref, \.params.saturation, fallback: 1), range: 0...1,
                  defaultValue: 1, color: Theme.soft, format: { $0 < 0.01 ? "Mono" : BarSlider.percent($0) })
        Text(g.blurb).font(Theme.ui(10.5)).foregroundStyle(Theme.textFaint)
    }

    @ViewBuilder private var lightControls: some View {
        SubHeader(title: "Light")
        BarSlider("Fixtures", value: Binding<Double>(
            get: { Double(clip.params.fixtures) },
            set: { model.clipBinding(ref, \.params.fixtures, fallback: 8).wrappedValue = Int($0.rounded()) }),
            range: 1...32, defaultValue: 8, color: Theme.amber, format: { "\(Int($0.rounded()))" })
        LabeledPills(label: "Orientation", options: [(true, "Vertical bars"), (false, "Horizontal bars")],
                     selection: model.clipBinding(ref, \.params.verticalFixtures, fallback: true), color: Theme.amber)
        LabeledPills(label: "Chase", options: ChasePattern.allCases.map { ($0, $0.displayName) },
                     selection: model.clipBinding(ref, \.params.chasePattern, fallback: .leftToRight), color: Theme.amber)
        LabeledPills(label: "Strobe rate", options: LightStrobeRate.allCases.map { ($0, $0.displayName) },
                     selection: model.clipBinding(ref, \.params.strobeRate, fallback: .quarter), color: Theme.amber)
        LabeledPills(label: "Colour", options: [(true, "White"), (false, "Colour")],
                     selection: model.clipBinding(ref, \.params.white, fallback: true), color: Theme.amber)
        LabeledPills(label: "Palette", options: [(0, "Fixed"), (1, "1 bar"), (2, "2"), (4, "4"), (8, "8"), (16, "16")],
                     selection: model.clipBinding(ref, \.params.paletteBars, fallback: 4), color: Theme.amber)
    }
}

// MARK: - Layer inspector

private struct LayerInspector: View {
    let model: AppModel
    let index: Int

    private func switches(icons: Bool) -> some View {
        HStack(spacing: 6) {
            ChipToggle(title: "Bypass", isOn: model.layerBinding(index, \.bypass, fallback: false), color: Theme.red,
                       systemImage: icons ? "eye.slash" : nil, minWidth: icons ? 90 : 0)
            ChipToggle(title: "Solo", isOn: model.layerBinding(index, \.solo, fallback: false), color: Theme.amber,
                       systemImage: icons ? "headphones" : nil, minWidth: icons ? 80 : 0)
            Spacer(minLength: 0)
            Button("Clear") { model.clearLayer(index) }.buttonStyle(ChipButtonStyle(color: Theme.hot))
        }
    }

    var body: some View {
        let layer = model.show.layers[min(max(index, 0), model.show.layers.count - 1)]
        Panel("Layer \(index + 1)", systemImage: "square.3.layers.3d") {
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 8) {
                    TextField("Layer name", text: model.layerBinding(index, \.name, fallback: ""))
                        .darkField()
                    BarSlider("Opacity", value: model.layerBinding(index, \.opacity, fallback: 1), range: 0...1, defaultValue: 1,
                              format: BarSlider.percent)
                    FieldRow(label: "Blend", labelWidth: 62) {
                        DarkMenu(title: layer.blend.displayName, systemImage: "circle.lefthalf.filled") {
                            ForEach(BlendMode.allCases) { b in Button(b.displayName) { model.show.layers[index].blend = b } }
                        }
                        Spacer()
                    }
                    ViewThatFits(in: .horizontal) {
                        switches(icons: true)
                        switches(icons: false)
                    }
                    SubHeader(title: "Audio modulation")
                    FieldRow(label: "Source", labelWidth: 62) {
                        DarkMenu(title: layer.modSource.displayName, systemImage: "waveform.path") {
                            ForEach(ModSource.allCases) { m in Button(m.displayName) { model.show.layers[index].modSource = m } }
                        }
                        Spacer()
                    }
                    BarSlider("Amount", value: model.layerBinding(index, \.modAmount, fallback: 1), range: 0...1, defaultValue: 1,
                              color: Theme.soft, format: BarSlider.percent)
                        .opacity(layer.modSource == .none ? 0.4 : 1)
                    SubHeader(title: "Auto-advance")
                    PillPicker(options: [(0, "Off"), (1, "1"), (2, "2"), (4, "4"), (8, "8"), (16, "16")],
                               selection: model.layerBinding(index, \.autoAdvanceBars, fallback: 0), color: Theme.green)
                    PillPicker(options: AdvanceMode.allCases.map { ($0, $0 == .next ? "Next" : "Random") },
                               selection: model.layerBinding(index, \.advanceMode, fallback: .next), color: Theme.green)
                        .opacity(layer.autoAdvanceBars == 0 ? 0.4 : 1)
                    Text(layer.autoAdvanceBars == 0 ? "Plays the triggered clip until changed."
                         : "Steps to the \(layer.advanceMode == .next ? "next" : "a random") filled cell every \(layer.autoAdvanceBars) bar\(layer.autoAdvanceBars == 1 ? "" : "s").")
                        .font(Theme.ui(10.5)).foregroundStyle(Theme.textFaint)
                }
                .padding(.trailing, 4)
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
    }
}
