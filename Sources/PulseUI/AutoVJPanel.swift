import SwiftUI
import PulseCore

/// Auto VJ: pre-select clips, FX and layers; PulseDeck rotates them on bar lines and drops.
struct AutoVJPanel: View {
    @Bindable var model: AppModel

    private static let bars: [(Int, String)] = [(4, "4"), (8, "8"), (16, "16"), (32, "32")]

    var body: some View {
        let ap = model.show.autopilot
        VStack(alignment: .leading, spacing: 10) {
            Panel("Auto VJ", systemImage: "sparkles") {
                Button("Step now") { model.autopilotStep() }.buttonStyle(ChipButtonStyle(height: 22))
            } content: {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        ChipToggle(title: ap.enabled ? "AUTO VJ ON" : "AUTO VJ OFF", isOn: model.binding(\.autopilot.enabled),
                                   color: Theme.accent, systemImage: "sparkles")
                        if let n = model.autoVJBarsToNextChange {
                            Text("next change in \(n) bar\(n == 1 ? "" : "s")")
                                .font(.system(size: 11, weight: .semibold).monospacedDigit()).foregroundStyle(Theme.textDim)
                        }
                        Spacer()
                    }
                    Text("Pick the clips, FX and layers below; Auto VJ rotates them on bar lines (and on drops). Triggering by hand restarts the clip countdown.")
                        .font(.system(size: 10.5)).foregroundStyle(Theme.textFaint)
                        .fixedSize(horizontal: false, vertical: true)
                    LabeledPills(label: "Order", options: AutoOrder.allCases.map { ($0, $0.displayName) },
                                 selection: model.binding(\.autopilot.order), labelWidth: 54)
                    ChipToggle(title: "Change on the drop", isOn: model.binding(\.autopilot.changeOnDrop), color: Theme.hot,
                               systemImage: "bolt.fill")
                    SubHeader(title: "Quiet parts & stops")
                    QuietToggles(model: model)
                }
            }

            Panel("Clips", systemImage: "square.grid.3x3") {
                ChipToggle(title: ap.changeColumns ? "On" : "Off", isOn: model.binding(\.autopilot.changeColumns), minWidth: 44)
            } content: {
                VStack(alignment: .leading, spacing: 8) {
                    LabeledPills(label: "Every", options: Self.bars.map { ($0.0, $0.1 + " bars") },
                                 selection: model.binding(\.autopilot.everyBars), labelWidth: 54)
                    LabeledPills(label: "Mode", options: AutoClipMode.allCases.map { ($0, $0.displayName) },
                                 selection: model.binding(\.autopilot.clipMode), labelWidth: 54)
                    HStack(spacing: 6) {
                        ChipToggle(title: "Edit pool on the grid", isOn: $model.autoVJEditPool, color: Theme.accent,
                                   systemImage: "hand.tap")
                        Spacer()
                    }
                    Text(ap.clipMode == .columns
                         ? "Click column headers in the grid to include or exclude them. \(model.autoVJColumnCandidates.count) column\(model.autoVJColumnCandidates.count == 1 ? "" : "s") with content in the pool."
                         : "Click cells in the grid to include or exclude them. Each layer picks one of its included cells — new combinations every change.")
                        .font(.system(size: 10.5)).foregroundStyle(Theme.textFaint)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 6) {
                        Button("All") { model.setAutoPool(.all) }.buttonStyle(ChipButtonStyle(height: 24, fill: true))
                        Button("None") { model.setAutoPool(.none) }.buttonStyle(ChipButtonStyle(height: 24, fill: true))
                        Button("Only with content") { model.setAutoPool(.onlyWithContent) }
                            .buttonStyle(ChipButtonStyle(height: 24, fill: true))
                    }
                }
            }

            Panel("FX", systemImage: "wand.and.stars") {
                ChipToggle(title: ap.changeFX ? "On" : "Off", isOn: model.binding(\.autopilot.changeFX), color: Theme.violet, minWidth: 44)
            } content: {
                VStack(alignment: .leading, spacing: 8) {
                    LabeledPills(label: "Every", options: Self.bars.map { ($0.0, $0.1 + " bars") },
                                 selection: model.binding(\.autopilot.fxEveryBars), color: Theme.violet, labelWidth: 54)
                    HStack(spacing: 6) {
                        Button("All presets") { model.show.autopilot.fxPool = [] }.buttonStyle(ChipButtonStyle(height: 22, fill: true))
                        Button("Calm only") {
                            model.show.autopilot.fxPool = FXPreset.all.filter { $0.intensity <= 0.35 }.map(\.name)
                        }.buttonStyle(ChipButtonStyle(height: 22, fill: true))
                        Button("Intense only") {
                            model.show.autopilot.fxPool = FXPreset.all.filter { $0.intensity >= 0.5 }.map(\.name)
                        }.buttonStyle(ChipButtonStyle(height: 22, fill: true))
                    }
                    ScrollView(.vertical) {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 112), spacing: 4)], alignment: .leading, spacing: 4) {
                        ForEach(FXPreset.all) { p in
                            Toggle(isOn: Binding(
                                get: { ap.fxPool.isEmpty || ap.fxPool.contains(p.name) },
                                set: { on in togglePreset(p.name, on) })) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(p.name).font(.system(size: 11.5, weight: .semibold)).lineLimit(1)
                                    IntensityBar(value: p.intensity).padding(.horizontal, -6).frame(width: 60)
                                }
                            }
                            .toggleStyle(.checkbox)
                        }
                    }
                    .padding(6)
                    }
                    .frame(height: 150)
                    .background(RoundedRectangle(cornerRadius: Theme.smallCorner).fill(Theme.well))
                    .overlay(RoundedRectangle(cornerRadius: Theme.smallCorner).strokeBorder(Theme.stroke))
                    Text(ap.fxPool.isEmpty ? "All presets in the pool." : "\(ap.fxPool.count) of \(FXPreset.all.count) presets in the pool.")
                        .font(.system(size: 10.5)).foregroundStyle(Theme.textFaint)
                    HStack(spacing: 6) {
                        ChipToggle(title: "Use column scenes", isOn: model.binding(\.autopilot.preferColumnScenes), color: Theme.violet,
                                   systemImage: "theatermask.and.paintbrush")
                        ChipToggle(title: "Hue drift", isOn: model.binding(\.autopilot.hueDrift), color: Theme.violet,
                                   systemImage: "paintpalette")
                    }
                }
            }

            Panel("Layers", systemImage: "square.3.layers.3d") {
                ChipToggle(title: ap.layerShuffle ? "Shuffle on" : "Shuffle off", isOn: model.binding(\.autopilot.layerShuffle),
                           color: Theme.green, systemImage: "shuffle")
            } content: {
                VStack(alignment: .leading, spacing: 8) {
                    LabeledPills(label: "Every", options: Self.bars.map { ($0.0, $0.1 + " bars") },
                                 selection: model.binding(\.autopilot.layerShuffleEveryBars), color: Theme.green, labelWidth: 54)
                    FieldRow(label: "Pool", labelWidth: 54) {
                        ForEach(0..<Show.layerCount, id: \.self) { i in
                            ChipToggle(title: "L\(i + 1)", isOn: Binding(
                                get: { ap.layerPool.indices.contains(i) ? ap.layerPool[i] : true },
                                set: { v in
                                    var p = model.show.autopilot.layerPool
                                    while p.count < Show.layerCount { p.append(true) }
                                    p[i] = v
                                    model.show.autopilot.layerPool = p
                                }), color: Theme.green, minWidth: 40)
                        }
                        Spacer(minLength: 0)
                    }
                    Text("Randomly bypasses some pool layers (never all). Turning Auto VJ off restores them.")
                        .font(.system(size: 10.5)).foregroundStyle(Theme.textFaint)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .opacity(ap.layerShuffle ? 1 : 0.5)
            }
        }
    }

    private func togglePreset(_ name: String, _ on: Bool) {
        var pool = model.show.autopilot.fxPool
        if pool.isEmpty { pool = FXPreset.all.map(\.name) }   // "all" → explicit list before removing one
        if on { if !pool.contains(name) { pool.append(name) } } else { pool.removeAll { $0 == name } }
        if Set(pool) == Set(FXPreset.all.map(\.name)) { pool = [] }
        if pool.isEmpty && !on { pool = FXPreset.all.map(\.name).filter { $0 != name } }   // never empty-by-unchecking
        model.show.autopilot.fxPool = pool
    }
}
