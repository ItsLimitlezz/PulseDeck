import SwiftUI
import PulseCore

struct ScreensPanel: View {
    let model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Text("\(model.show.screens.count) output\(model.show.screens.count == 1 ? "" : "s")")
                    .font(Theme.ui(11, .semibold)).foregroundStyle(Theme.textDim)
                Text("· \(model.displays.count) display\(model.displays.count == 1 ? "" : "s") connected")
                    .font(Theme.ui(11)).foregroundStyle(Theme.textFaint)
                Spacer()
                Button { model.refreshDisplays() } label: { Image(systemName: "arrow.clockwise") }
                    .buttonStyle(ChipButtonStyle(height: 26)).help("Refresh displays")
                Menu {
                    ForEach(ResolutionPreset.all) { p in Button(p.name) { model.addScreen(preset: p) } }
                } label: {
                    Label("Add output", systemImage: "plus")
                        .font(Theme.ui(11.5, .bold))
                        .foregroundStyle(.black)
                        .padding(.horizontal, 10).frame(height: 26)
                        .background(RoundedRectangle(cornerRadius: Theme.smallCorner).fill(Theme.accent))
                }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
            }
            if !model.show.screens.isEmpty { IdentifyAllButton(model: model) }
            StageSummaryCard(model: model)
            VenueLayoutMenu(model: model)
            StageNoticeView(model: model)
            ForEach(model.show.screens) { screen in
                ScreenCard(model: model, screen: screen, number: model.screenNumber(screen.id) ?? 0, expanded: model.expandedScreenID == screen.id)
            }
            if model.show.screens.isEmpty {
                Text("No outputs. Add one to start sending visuals to a display or window.")
                    .font(Theme.ui(12)).foregroundStyle(Theme.textFaint)
                    .frame(maxWidth: .infinity, minHeight: 60)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - Screen card

private struct ScreenCard: View {
    let model: AppModel
    let screen: ScreenConfig
    let number: Int
    let expanded: Bool

    private var id: UUID { screen.id }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            FullscreenButton(model: model, screen: screen)
                .padding(.horizontal, 10).padding(.bottom, 9)
            if expanded {
                Rectangle().fill(Theme.stroke).frame(height: 1)
                details.padding(12)
            }
        }
        .background(RoundedRectangle(cornerRadius: Theme.corner, style: .continuous).fill(Theme.panel))
        .overlay(RoundedRectangle(cornerRadius: Theme.corner, style: .continuous)
            .strokeBorder(expanded ? Theme.accent.opacity(0.45) : Theme.stroke))
    }

    private var header: some View {
        HStack(spacing: 8) {
            Button { model.updateScreen(id: id) { $0.enabled.toggle() } } label: {
                Image(systemName: "power")
                    .font(Theme.ui(12, .black))
                    .foregroundStyle(screen.enabled ? Color.black : Theme.textFaint)
                    .frame(width: 26, height: 26)
                    .background(Circle().fill(screen.enabled ? Theme.green : Theme.well))
                    .overlay(Circle().strokeBorder(screen.enabled ? Theme.green : Theme.strokeStrong))
            }
            .buttonStyle(.plain)
            .help(screen.enabled ? "Output on — click to close its window" : "Output off — click to open")

            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 5) {
                    Text(verbatim: "\(number)  \(screen.name)").font(Theme.ui(12.5, .bold)).foregroundStyle(Theme.text).lineLimit(1)
                    if screen.wall.enabled { tag("WALL \(screen.wall.columns)×\(screen.wall.rows)", Theme.soft) }
                    if screen.led.enabled { tag("LED", Theme.amber) }
                    if screen.fullscreen { tag("FULL", Theme.accent) }
                    if model.isMappedToStage(screen) { tag("STAGE", Theme.green) }
                    if model.previewScreenID == id { tag("PREVIEW", Theme.textDim) }
                }
                Text(verbatim: "\(screen.width)×\(screen.height) · \(rotationText) · \(displayLabel(screen.assignedDisplay(in: model.displays), assigned: screen.hasDisplay, name: screen.displayName))")
                    .font(Theme.ui(10.5, .medium).monospacedDigit())
                    .foregroundStyle(Theme.textFaint).lineLimit(1)
            }
            Spacer(minLength: 4)
            IdentifyButton(model: model, screenID: id)
            Image(systemName: "chevron.down")
                .font(Theme.ui(11, .bold))
                .foregroundStyle(Theme.textDim)
                .rotationEffect(.degrees(expanded ? 180 : 0))
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
        .contentShape(Rectangle())
        .onTapGesture {
            withAnimation(.snappy(duration: 0.2)) { model.expandedScreenID = expanded ? nil : id }
        }
        .rightClickMenu {
            let model = self.model, id = self.id
            return [
                .action("Show in preview", symbol: "eye") { model.previewScreenID = id },
                .action("Remove output", symbol: "trash", destructive: true) { model.removeScreen(id: id) },
            ]
        }
    }

    private var rotationText: String { screen.rotation == .r0 ? "0°" : "\(screen.rotation.rawValue)°" }

    private func tag(_ t: String, _ c: Color) -> some View {
        Text(t).font(Theme.ui(8.5, .heavy)).foregroundStyle(c)
            .padding(.horizontal, 4).padding(.vertical, 1)
            .overlay(RoundedRectangle(cornerRadius: Theme.smallCorner).strokeBorder(c.opacity(0.7)))
    }

    func displayLabel(_ display: DisplayInfo?, assigned: Bool, name: String?) -> String {
        guard assigned else { return "Window" }
        return display?.name ?? "\(name ?? "Display") (disconnected)"
    }

    // MARK: Details

    @ViewBuilder private var details: some View {
        VStack(alignment: .leading, spacing: 8) {
            FieldRow(label: "Name", labelWidth: 70) {
                TextField("Name", text: model.screenBinding(id, \.name, fallback: "")).darkField()
                Button { model.previewScreenID = id } label: { Image(systemName: "eye") }
                    .buttonStyle(ChipButtonStyle(isOn: model.previewScreenID == id, height: 24)).help("Show this output in the preview")
                Button { model.removeScreen(id: id) } label: { Image(systemName: "trash") }
                    .buttonStyle(ChipButtonStyle(color: Theme.red, height: 24)).help("Remove output")
            }
            FieldRow(label: "Resolution", labelWidth: 70) {
                DarkMenu(title: ResolutionPreset.all.first { $0.width == screen.width && $0.height == screen.height }?.name ?? "Custom",
                         systemImage: "aspectratio", flexible: true) {
                    ForEach(ResolutionPreset.all) { p in
                        Button(p.name) { model.updateScreen(id: id) { $0.width = p.width; $0.height = p.height } }
                    }
                }
                TextField("W", value: model.screenBinding(id, \.width, fallback: 1920), format: .number.grouping(.never))
                    .darkField().frame(width: 58)
                Text("×").foregroundStyle(Theme.textFaint)
                TextField("H", value: model.screenBinding(id, \.height, fallback: 1080), format: .number.grouping(.never))
                    .darkField().frame(width: 58)
            }
            FieldRow(label: "Display", labelWidth: 70) {
                displayMenu(title: displayLabel(screen.assignedDisplay(in: model.displays), assigned: screen.hasDisplay, name: screen.displayName)) { d in
                    model.assignDisplay(d, toScreen: id)
                }
                ChipToggle(title: "Fullscreen", isOn: model.screenBinding(id, \.fullscreen, fallback: false),
                           systemImage: "arrow.up.left.and.arrow.down.right")
            }
            LabeledPills(label: "Rotation", options: OutputRotation.allCases.map { ($0, "\($0.rawValue)°") },
                         selection: model.screenBinding(id, \.rotation, fallback: .r0), labelWidth: 70)
            RealSizeFields(model: model, screen: screen)
            FieldRow(label: "Stage", labelWidth: 70) {
                Toggle("On stage", isOn: Binding(
                    get: { screen.stageRegion != nil },
                    set: { $0 ? model.addToStage(screenID: id) : model.removeFromStage(screenID: id) }))
                    .toggleStyle(.checkbox)
                    .font(Theme.ui(11.5, .semibold))
                if model.isMappedToStage(screen) {
                    Text("MAPPED TO STAGE").font(Theme.ui(9, .heavy)).foregroundStyle(.black)
                        .padding(.horizontal, 5).padding(.vertical, 2)
                        .background(RoundedRectangle(cornerRadius: Theme.smallCorner).fill(Theme.green))
                }
                Spacer(minLength: 0)
                Button("Edit stage…") { model.selectedStageScreenID = screen.stageRegion != nil ? id : model.selectedStageScreenID; model.stageEditorOpen = true }
                    .buttonStyle(ChipButtonStyle(height: 24))
            }
            if model.isMappedToStage(screen) {
                Text("This output shows its patch of the Stage: fit, pan/zoom and layers come from the Stage canvas. Rotation and LED look still apply.")
                    .font(Theme.ui(10.5)).foregroundStyle(Theme.textFaint)
                    .fixedSize(horizontal: false, vertical: true)
            }
            VStack(alignment: .leading, spacing: 8) {
            LabeledPills(label: "Fit", options: FitMode.allCases.map { ($0, $0.rawValue.capitalized) },
                         selection: model.screenBinding(id, \.fit, fallback: .cover), labelWidth: 70)
            HStack(spacing: 6) {
                BarSlider("Pan X", value: model.screenBinding(id, \.panX, fallback: 0), range: -1...1, defaultValue: 0, bipolar: true)
                BarSlider("Pan Y", value: model.screenBinding(id, \.panY, fallback: 0), range: -1...1, defaultValue: 0, bipolar: true)
                BarSlider("Zoom", value: model.screenBinding(id, \.zoom, fallback: 1), range: 1...4, defaultValue: 1,
                          format: { String(format: "%.2f×", $0) })
            }
            FieldRow(label: "Layers", labelWidth: 70) {
                ForEach(0..<Show.layerCount, id: \.self) { i in
                    ChipToggle(title: "L\(i + 1)", isOn: Binding(
                        get: { screen.layerMask.indices.contains(i) ? screen.layerMask[i] : true },
                        set: { v in model.updateScreen(id: id) { s in
                            while s.layerMask.count < Show.layerCount { s.layerMask.append(true) }
                            s.layerMask[i] = v
                        } }), minWidth: 40)
                }
                Spacer(minLength: 0)
            }
            }
            .disabled(model.isMappedToStage(screen))
            .opacity(model.isMappedToStage(screen) ? 0.35 : 1)
            ledSection
            wallSection
        }
    }

    @ViewBuilder private var ledSection: some View {
        let led = screen.led
        SubHeader(title: "LED wall look")
        HStack(spacing: 6) {
            ChipToggle(title: led.enabled ? "On" : "Off", isOn: model.screenBinding(id, \.led.enabled, fallback: false),
                       color: Theme.amber, systemImage: "circle.grid.3x3.fill", minWidth: 64)
            PillPicker(options: [(true, "Round"), (false, "Square")],
                       selection: model.screenBinding(id, \.led.round, fallback: true), color: Theme.amber)
        }
        if led.enabled {
            BarSlider("LEDs across", value: Binding<Double>(
                get: { Double(led.ledsAcross) },
                set: { v in model.updateScreen(id: id) { $0.led.ledsAcross = Int(v.rounded()) } }),
                range: 32...128, defaultValue: 64, color: Theme.amber, format: { "\(Int($0.rounded()))" })
            HStack(spacing: 6) {
                BarSlider("Gap", value: model.screenBinding(id, \.led.gap, fallback: 0.3), range: 0...0.8, defaultValue: 0.3,
                          color: Theme.amber, format: BarSlider.percent)
                BarSlider("Bloom", value: model.screenBinding(id, \.led.bloom, fallback: 0.4), range: 0...1, defaultValue: 0.4,
                          color: Theme.amber, format: BarSlider.percent)
                BarSlider("Boost", value: model.screenBinding(id, \.led.boost, fallback: 1.4), range: 1...3, defaultValue: 1.4,
                          color: Theme.amber, format: { String(format: "%.1f×", $0) })
            }
        }
    }

    private static let wallPresets: [(String, Int, Int)] = [("2×1", 2, 1), ("2×2", 2, 2), ("3×1", 3, 1)]

    @ViewBuilder private var wallSection: some View {
        let wall = screen.wall
        SubHeader(title: "Video wall (multi-monitor)")
        HStack(spacing: 6) {
            ChipToggle(title: wall.enabled ? "On" : "Off", isOn: model.screenBinding(id, \.wall.enabled, fallback: false),
                       color: Theme.soft, systemImage: "rectangle.split.2x2", minWidth: 64)
            PillPicker(options: Self.wallPresets.map { ($0.0, $0.0) } + [("custom", "Custom")],
                       selection: Binding(
                        get: { Self.wallPresets.first { $0.1 == wall.columns && $0.2 == wall.rows }?.0 ?? "custom" },
                        set: { key in
                            guard let p = Self.wallPresets.first(where: { $0.0 == key }) else { return }
                            model.updateScreen(id: id) { $0.wall.columns = p.1; $0.wall.rows = p.2 }
                        }), color: Theme.soft)
        }
        if wall.enabled {
            HStack(spacing: 10) {
                Stepper(value: model.screenBinding(id, \.wall.columns, fallback: 2), in: 1...8) {
                    Text("\(wall.columns) col").font(Theme.ui(11, .semibold).monospacedDigit())
                }
                Stepper(value: model.screenBinding(id, \.wall.rows, fallback: 1), in: 1...8) {
                    Text("\(wall.rows) row").font(Theme.ui(11, .semibold).monospacedDigit())
                }
                Spacer()
                let c = WallLayout.canvasSize(tileWidth: screen.width, tileHeight: screen.height, wall: wall)
                Text(verbatim: "canvas \(c.width)×\(c.height)")
                    .font(Theme.ui(10.5, .medium).monospacedDigit()).foregroundStyle(Theme.textFaint)
            }
            HStack(spacing: 6) {
                mmField("Bezel", \.wall.bezelMM, 12)
                mmField("Panel W", \.wall.panelWidthMM, 597)
                mmField("Panel H", \.wall.panelHeightMM, 336)
            }
            Text("Resolution above is per tile (one monitor). Bezel = gap between the active areas of two neighbours.")
                .font(Theme.ui(10)).foregroundStyle(Theme.textFaint).fixedSize(horizontal: false, vertical: true)
            Grid(horizontalSpacing: 6, verticalSpacing: 6) {
                ForEach(0..<max(1, wall.rows), id: \.self) { r in
                    GridRow {
                        ForEach(0..<max(1, wall.columns), id: \.self) { c in
                            let i = r * max(1, wall.columns) + c
                            let tileAssigned = wall.tileDisplayIDs.indices.contains(i) && wall.tileDisplayIDs[i] != nil
                            VStack(alignment: .leading, spacing: 3) {
                                Text("Tile \(c + 1),\(r + 1)").font(Theme.ui(9, .heavy)).foregroundStyle(Theme.textFaint)
                                displayMenu(title: displayLabel(wall.tileDisplay(i, in: model.displays), assigned: tileAssigned, name: nil)) { d in
                                    model.updateScreen(id: id) { $0.wall.assign(display: d, toTile: i) }
                                }
                            }
                            .padding(6)
                            .background(RoundedRectangle(cornerRadius: Theme.smallCorner).fill(Theme.well))
                        }
                    }
                }
            }
        }
    }

    private func mmField(_ label: String, _ kp: WritableKeyPath<ScreenConfig, Float>, _ fallback: Float) -> some View {
        HStack(spacing: 4) {
            Text(label).font(Theme.ui(10.5, .semibold)).foregroundStyle(Theme.textDim).lineLimit(1)
            TextField(label, value: model.screenBinding(id, kp, fallback: fallback), format: .number.precision(.fractionLength(0...1)))
                .darkField()
            Text("mm").font(Theme.ui(10)).foregroundStyle(Theme.textFaint)
        }
    }

    private func displayMenu(title: String, onSelect: @escaping (DisplayInfo?) -> Void) -> some View {
        DarkMenu(title: title, systemImage: "display", flexible: true) {
            Button("Window (no display)") { onSelect(nil) }
            Divider()
            ForEach(model.displays) { d in
                Button("\(d.name)  ·  \(d.pixelWidth)×\(d.pixelHeight)\(d.isMain ? "  (main)" : "")") { onSelect(d) }
            }
        }
    }
}

// MARK: - Stage summary

private struct StageSummaryCard: View {
    let model: AppModel

    var body: some View {
        let stage = model.show.stage
        let mapped = model.show.screens.filter { $0.stageRegion != nil }.count
        HStack(spacing: 10) {
            Image(systemName: "rectangle.3.group")
                .font(Theme.ui(16, .bold))
                .foregroundStyle(stage.enabled ? Theme.green : Theme.textFaint)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    Text("Stage").font(Theme.ui(12.5, .bold))
                    Text(stage.enabled ? "ON" : "OFF").font(Theme.ui(9, .heavy))
                        .foregroundStyle(stage.enabled ? .black : Theme.textDim)
                        .padding(.horizontal, 4).padding(.vertical, 1)
                        .background(RoundedRectangle(cornerRadius: Theme.smallCorner).fill(stage.enabled ? Theme.green : Theme.well))
                }
                Text(verbatim: "\(stage.width)×\(stage.height) · \(mapped) screen\(mapped == 1 ? "" : "s") mapped · spanning content")
                    .font(Theme.ui(10.5, .medium).monospacedDigit()).foregroundStyle(Theme.textFaint)
            }
            Spacer(minLength: 4)
            Button { model.stageEditorOpen = true } label: { Label("Stage editor", systemImage: "square.and.pencil") }
                .buttonStyle(ChipButtonStyle(color: Theme.green, isOn: true, height: 28))
                .help("Map several screens onto one shared canvas (⇧⌘E)")
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: Theme.corner, style: .continuous).fill(Theme.panel))
        .overlay(RoundedRectangle(cornerRadius: Theme.corner, style: .continuous)
            .strokeBorder(stage.enabled ? Theme.green.opacity(0.45) : Theme.stroke))
    }
}

// MARK: - Fullscreen

/// Always-visible "Go fullscreen" control for an output, named after its target display.
struct FullscreenButton: View {
    let model: AppModel
    let screen: ScreenConfig
    var compact = false

    var body: some View {
        let target = model.fullscreenTarget(for: screen)
        let on = screen.fullscreen
        let displayName = target?.name ?? screen.displayName ?? "main display"
        Button { model.toggleFullscreen(screenID: screen.id) } label: {
            HStack(spacing: 6) {
                Image(systemName: on ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                if compact {
                    Text(on ? "Exit" : "Fullscreen")
                } else {
                    Text(on ? "Exit fullscreen" : "Go fullscreen").fontWeight(.heavy)
                    Text("on \(displayName)").fontWeight(.medium).opacity(0.75).lineLimit(1).truncationMode(.tail)
                }
            }
            .frame(maxWidth: compact ? nil : .infinity)
        }
        .buttonStyle(ChipButtonStyle(color: Theme.accent, isOn: on, height: compact ? 26 : 30, fill: !compact))
        .help(on ? "Leave fullscreen on \(displayName). Esc or ⌘. also exits."
              : "Fullscreen “\(screen.name)” on \(displayName)\(!screen.hasDisplay ? " (auto: a display without the control window)" : ""). Esc or ⌘. to exit; ⌃⌘F or double-click the output toggles it.")
        .overlay(alignment: .trailing) {
            if !compact && !on && !model.displays.isEmpty {
                Menu {
                    ForEach(model.displays) { d in
                        Button("Fullscreen on \(d.name)\(d.id == model.controlDisplayID ? "  (covers the controls)" : "")") {
                            model.goFullscreen(screenID: screen.id, on: d)
                        }
                    }
                } label: {
                    Image(systemName: "chevron.down")
                        .font(Theme.ui(10, .heavy))
                        .foregroundStyle(Theme.text)
                        .frame(width: 30, height: 30)
                        .contentShape(Rectangle())
                }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                .help("Choose the display to go fullscreen on")
            }
        }
    }
}
