import SwiftUI
import PulseCore

// MARK: - Notice

/// Result of the last matching / layout change, with undo.
struct StageNoticeView: View {
    let model: AppModel

    var body: some View {
        if let notice = model.stageNotice {
            let color = notice.isWarning ? Theme.amber : Theme.green
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Image(systemName: notice.isWarning ? "exclamationmark.triangle.fill" : "checkmark.circle.fill").foregroundStyle(color)
                    Text(notice.title).font(Theme.ui(12, .bold)).foregroundStyle(Theme.text)
                    Spacer(minLength: 4)
                    if model.canUndoStageChange {
                        Button("Undo") { model.undoStageChange() }.buttonStyle(ChipButtonStyle(height: 22))
                    }
                    Button { model.dismissStageNotice() } label: { Image(systemName: "xmark") }
                        .buttonStyle(ChipButtonStyle(height: 22)).help("Dismiss")
                }
                ForEach(notice.lines, id: \.self) { line in
                    Text(line).font(Theme.ui(11)).foregroundStyle(Theme.textDim)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: Theme.corner, style: .continuous).fill(Theme.panel))
            .overlay(RoundedRectangle(cornerRadius: Theme.corner, style: .continuous).strokeBorder(color))
        }
    }
}

// MARK: - Identify

/// "Identify screens" for all outputs, with a reminder while the audience can see it.
struct IdentifyAllButton: View {
    let model: AppModel

    var body: some View {
        let on = model.testPattern.isOn
        VStack(alignment: .leading, spacing: 6) {
            Button { model.setIdentifyAll(!on) } label: {
                Label(on ? "Stop identifying" : "Identify screens", systemImage: "viewfinder").frame(maxWidth: .infinity)
            }
            .buttonStyle(ChipButtonStyle(isOn: on, height: 28, fill: true))
            .help("Show each output's number, name, resolution and an alignment grid on the output itself (⇧⌘I)")
            if on {
                Text(model.show.fx.blackout ? "The test pattern is on, but blackout keeps the outputs black."
                                            : "The outputs show a test pattern instead of the visuals.")
                    .font(Theme.ui(10.5)).foregroundStyle(Theme.amber)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// Test pattern on one output.
struct IdentifyButton: View {
    let model: AppModel
    let screenID: UUID

    var body: some View {
        let on = model.testPattern.shows(screenID)
        Button { model.toggleIdentify(screenID: screenID) } label: { Image(systemName: "viewfinder") }
            .buttonStyle(ChipButtonStyle(isOn: on, height: 24))
            .help(on ? "Stop the test pattern on this output" : "Show the test pattern on this output only")
            .accessibilityLabel(on ? "Stop identifying" : "Identify")
    }
}

// MARK: - Real size

/// Picture width × height in mm, filled in from the display when it reports a credible size.
struct RealSizeFields: View {
    let model: AppModel
    let screen: ScreenConfig
    var labelWidth: CGFloat = 70

    var body: some View {
        let known = screen.realWorldSize(displays: model.displays)
        VStack(alignment: .leading, spacing: 4) {
            FieldRow(label: "Real size", labelWidth: labelWidth) {
                if known?.source == .wall, let s = known?.size {
                    Text(verbatim: "\(Int(s.widthMM.rounded())) × \(Int(s.heightMM.rounded())) mm")
                        .font(Theme.ui(12, .medium).monospacedDigit()).foregroundStyle(Theme.text)
                    Spacer(minLength: 0)
                } else {
                    side("Width", width: true, value: known?.size.widthMM)
                    Text("×").foregroundStyle(Theme.textFaint)
                    side("Height", width: false, value: known?.size.heightMM)
                    Text("mm").font(Theme.ui(11)).foregroundStyle(Theme.textFaint)
                    if known?.source == .entered {
                        Button { model.setPhysicalSize(screenID: screen.id, nil) } label: { Image(systemName: "arrow.uturn.backward") }
                            .buttonStyle(ChipButtonStyle(height: 24)).help("Forget this and use the size the display reports")
                    }
                }
            }
            Text(caption(known?.source))
                .font(Theme.ui(10.5)).foregroundStyle(known == nil ? Theme.amber : Theme.textFaint)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func caption(_ source: ScreenConfig.SizeSource?) -> String {
        switch source {
        case .entered: "Entered by hand."
        case .display: "Reported by the display. Measure to be sure: projectors and LED panels often get it wrong."
        case .wall: "From the wall's panel size and bezel."
        case nil: "Not known. Measure the picture itself, without the frame."
        }
    }

    private func side(_ title: String, width: Bool, value: Double?) -> some View {
        let id = screen.id
        return TextField(title, value: Binding<Double?>(get: { value }, set: { model.setPhysicalSide(screenID: id, width: width, mm: $0) }),
                         format: FloatingPointFormatStyle<Double>().precision(.fractionLength(0...1)).grouping(.never))
            .darkField()
    }
}

// MARK: - Gaps

/// Gaps between neighbouring screens and the "match real-world size" action.
struct RealWorldPanel: View {
    let model: AppModel

    var body: some View {
        let items = model.realWorldItems(displays: model.displays)
        let pairs = RealWorldLayout.neighbours(items)
        Panel("Real-world size", systemImage: "ruler") {
            VStack(alignment: .leading, spacing: 8) {
                FieldRow(label: "Gap", labelWidth: 52) {
                    TextField("Gap", value: Binding<Double>(
                        get: { model.show.stage.gapMM },
                        set: { model.show.stage.gapMM = Self.clamped($0) }), format: Self.format).darkField()
                    Text("mm between all screens").font(Theme.ui(11)).foregroundStyle(Theme.textFaint).lineLimit(1)
                }
                if pairs.count > 1 || !model.show.stage.gaps.isEmpty {
                    ForEach(pairs, id: \.self) { pair in pairRow(pair.a, pair.b) }
                }
                Button { model.matchRealWorldSize() } label: { Label("Match real-world size", systemImage: "ruler") }
                    .buttonStyle(ChipButtonStyle(height: 26, fill: true))
                    .disabled(items.isEmpty)
                Text("Keeps the current order and alignment, and scales every screen so things keep their size from one to the next. Measure gaps from picture to picture; a negative gap is an overlap.")
                    .font(Theme.ui(10.5)).foregroundStyle(Theme.textFaint)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private static var format: FloatingPointFormatStyle<Double> {
        FloatingPointFormatStyle<Double>().precision(.fractionLength(0...1)).grouping(.never)
    }

    private static func clamped(_ v: Double) -> Double {
        v.isFinite ? min(max(v, StageSettings.gapRange.lowerBound), StageSettings.gapRange.upperBound) : 0
    }

    private func pairRow(_ a: UUID, _ b: UUID) -> some View {
        let own = model.show.stage.gaps.contains { $0.joins(a, b) }
        return HStack(spacing: 6) {
            Text(verbatim: "\(label(a)) to \(label(b))").font(Theme.ui(11, .semibold)).foregroundStyle(own ? Theme.text : Theme.textDim)
                .lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 4)
            TextField("Gap", value: Binding<Double>(
                get: { model.show.stage.gap(between: a, and: b) },
                set: { v in
                    guard v != model.show.stage.gap(between: a, and: b) else { return }
                    model.show.stage.setGap(between: a, and: b, mm: v)
                }), format: Self.format).darkField().frame(width: 70)
            Text("mm").font(Theme.ui(11)).foregroundStyle(Theme.textFaint)
            Button { model.show.stage.setGap(between: a, and: b, mm: nil) } label: { Image(systemName: "arrow.uturn.backward") }
                .buttonStyle(ChipButtonStyle(height: 24)).help("Use the gap for all screens")
                .disabled(!own).opacity(own ? 1 : 0.35)
        }
    }

    private func label(_ id: UUID) -> String {
        guard let i = model.show.screens.firstIndex(where: { $0.id == id }) else { return "?" }
        return "\(i + 1) \(model.show.screens[i].name)"
    }
}

// MARK: - Venue layouts

struct VenueLayoutsPanel: View {
    let model: AppModel
    @State private var newName = ""
    @State private var renaming: UUID?
    @State private var renameText = ""
    @State private var confirm: Confirmation?

    private struct Confirmation: Identifiable {
        enum Action { case overwrite, delete }
        var action: Action
        var layout: VenueLayout
        var id: UUID { layout.id }
    }

    var body: some View {
        Panel("Venue layouts", systemImage: "mappin.and.ellipse") {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(model.venueLayouts) { v in
                    if renaming == v.id { renameRow(v) } else { row(v) }
                }
                HStack(spacing: 6) {
                    TextField("Name of the venue", text: $newName).darkField().onSubmit { save() }
                    Button("Save layout") { save() }.buttonStyle(ChipButtonStyle(height: 24))
                        .disabled(newName.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                Text("Remembers the stage and each output's position, display, rotation, fit, wall and real size. Works in every show.")
                    .font(Theme.ui(10.5)).foregroundStyle(Theme.textFaint)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .confirmationDialog(confirmTitle, isPresented: Binding(get: { confirm != nil }, set: { if !$0 { confirm = nil } }), presenting: confirm) { c in
            switch c.action {
            case .overwrite: Button("Replace") { model.overwriteVenueLayout(id: c.layout.id) }
            case .delete: Button("Delete", role: .destructive) { model.deleteVenueLayout(id: c.layout.id) }
            }
            Button("Cancel", role: .cancel) {}
        } message: { c in
            Text(c.action == .overwrite ? "The saved positions and displays are replaced with the current ones." : "This can't be undone. The current setup stays as it is.")
        }
    }

    private var confirmTitle: String {
        guard let c = confirm else { return "" }
        return c.action == .overwrite ? "Replace “\(c.layout.name)” with the current setup?" : "Delete “\(c.layout.name)”?"
    }

    private func save() {
        guard !newName.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        if model.saveVenueLayout(name: newName) != nil { newName = "" }
    }

    private func row(_ v: VenueLayout) -> some View {
        let current = model.currentVenueID == v.id
        return HStack(spacing: 6) {
            VStack(alignment: .leading, spacing: 0) {
                Text(v.name).font(Theme.ui(12, .bold)).foregroundStyle(current ? Theme.accent : Theme.text).lineLimit(1)
                Text(verbatim: "\(v.screens.count) output\(v.screens.count == 1 ? "" : "s") · \(v.savedAt.formatted(date: .abbreviated, time: .omitted))")
                    .font(Theme.ui(10.5)).foregroundStyle(Theme.textFaint).lineLimit(1)
            }
            Spacer(minLength: 4)
            Button("Apply") { model.applyVenueLayout(id: v.id) }.buttonStyle(ChipButtonStyle(height: 24))
            Menu {
                Button("Replace with current setup…") { confirm = Confirmation(action: .overwrite, layout: v) }
                Button("Rename…") { renameText = v.name; renaming = v.id }
                Divider()
                Button("Delete…", role: .destructive) { confirm = Confirmation(action: .delete, layout: v) }
            } label: {
                Image(systemName: "ellipsis")
            }
            .menuStyle(.button).buttonStyle(ChipButtonStyle(height: 24)).menuIndicator(.hidden).fixedSize()
            .accessibilityLabel("More for \(v.name)")
        }
    }

    private func renameRow(_ v: VenueLayout) -> some View {
        HStack(spacing: 6) {
            TextField("Name", text: $renameText).darkField().onSubmit { finishRename(v.id) }
            Button("Rename") { finishRename(v.id) }.buttonStyle(ChipButtonStyle(height: 24))
            Button("Cancel") { renaming = nil }.buttonStyle(ChipButtonStyle(height: 24))
        }
    }

    private func finishRename(_ id: UUID) {
        model.renameVenueLayout(id: id, to: renameText)
        renaming = nil
    }
}

/// Quick access to the layouts from the Screens panel.
struct VenueLayoutMenu: View {
    let model: AppModel

    var body: some View {
        if !model.venueLayouts.isEmpty {
            FieldRow(label: "Venue", labelWidth: 52) {
                DarkMenu(title: model.venueLayouts.first { $0.id == model.currentVenueID }?.name ?? "Apply a layout", systemImage: "mappin.and.ellipse", flexible: true) {
                    ForEach(model.venueLayouts) { v in Button(v.name) { model.applyVenueLayout(id: v.id) } }
                }
            }
        }
    }
}
