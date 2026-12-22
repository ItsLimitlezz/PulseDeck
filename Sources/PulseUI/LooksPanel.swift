import SwiftUI
import PulseCore

/// Genre Looks browser: ready-made generator stacks + FX scenes per genre.
struct LooksPanel: View {
    let model: AppModel

    var body: some View {
        let target = model.lookTargetColumn
        VStack(alignment: .leading, spacing: 10) {
            Panel("Genre looks", systemImage: "theatermask.and.paintbrush") {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Each look fills a column with layered generators and stores an FX scene that switches in when the column is triggered.")
                        .font(Theme.ui(10.5)).foregroundStyle(Theme.textFaint)
                        .fixedSize(horizontal: false, vertical: true)
                    FieldRow(label: "Column", labelWidth: 52) {
                        PillPicker(options: model.show.columns(inBank: model.show.visibleBank).map { ($0, "\(Bank.slot(ofColumn: $0) + 1)") },
                                   selection: Binding(get: { model.lookTargetColumn }, set: { model.lookTargetColumn = $0 }),
                                   color: Theme.soft)
                    }
                    let current = model.show.columnLooks.indices.contains(target) ? model.show.columnLooks[target] : nil
                    Text(columnStatus(target, look: current))
                        .font(Theme.ui(10.5, .medium)).foregroundStyle(Theme.textDim)
                    Button { model.confirmApplyGenreBank() } label: {
                        Label(model.show.banks.count > 1 ? "Fill \(model.show.banks[model.show.visibleBank].name) with genre looks" : "Load genre bank into columns 1–8", systemImage: "square.grid.3x3.fill")
                    }
                    .buttonStyle(ChipButtonStyle(color: Theme.accent, isOn: true, height: 30, fill: true))
                    .help("Fills columns 1–8 of the bank on screen with the first eight looks. Asks before replacing existing clips.")
                }
            }
            ForEach(GenreLook.all) { look in
                LookCard(model: model, look: look, targetColumn: target,
                         appliedColumns: model.show.columns(inBank: model.show.visibleBank).filter {
                             model.show.columnLooks.indices.contains($0) && model.show.columnLooks[$0] == look.name
                         })
            }
        }
    }

    private func columnStatus(_ c: Int, look: String?) -> String {
        let n = Bank.slot(ofColumn: c) + 1
        if let look { return "Column \(n) has the \(look) look." }
        return model.columnHasContent(c) ? "Column \(n) has clips — applying replaces them." : "Column \(n) is empty."
    }
}

private struct LookCard: View {
    let model: AppModel
    let look: GenreLook
    let targetColumn: Int
    let appliedColumns: [Int]

    var body: some View {
        let inRange = model.show.audio.bpmMin == look.bpmMin && model.show.audio.bpmMax == look.bpmMax
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 10) {
                LookSwatch(look: look)
                    .frame(width: 92, height: 58)
                    .clipShape(RoundedRectangle(cornerRadius: Theme.smallCorner, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: Theme.smallCorner, style: .continuous).strokeBorder(Theme.strokeStrong))
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(look.name.uppercased()).font(Theme.display(14)).foregroundStyle(Theme.text)
                        Text("\(Int(look.bpmMin))–\(Int(look.bpmMax)) BPM")
                            .font(Theme.ui(9.5, .heavy).monospacedDigit())
                            .foregroundStyle(inRange ? .black : Theme.textDim)
                            .padding(.horizontal, 5).padding(.vertical, 1.5)
                            .background(RoundedRectangle(cornerRadius: Theme.smallCorner).fill(inRange ? Theme.green : Theme.well))
                        Spacer(minLength: 0)
                        if !appliedColumns.isEmpty {
                            Text("COL " + appliedColumns.map { "\(Bank.slot(ofColumn: $0) + 1)" }.joined(separator: ","))
                                .font(Theme.ui(8.5, .heavy)).foregroundStyle(Theme.soft)
                        }
                    }
                    Text(look.tagline)
                        .font(Theme.ui(11)).foregroundStyle(Theme.textDim)
                        .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 4) {
                        ForEach(Array(look.layers.enumerated()), id: \.offset) { _, l in
                            if let g = l.clip.content.generator {
                                Label(g.displayName, systemImage: g.symbolName)
                                    .labelStyle(.iconOnly)
                                    .font(Theme.ui(10, .bold))
                                    .foregroundStyle(.white.opacity(0.85))
                                    .frame(width: 20, height: 20)
                                    .background(Circle().fill(Theme.hue(l.clip.params.hue1, s: 0.8 * Double(l.clip.params.saturation), b: 0.45)))
                                    .overlay(Circle().strokeBorder(Theme.strokeStrong))
                                    .help("\(g.displayName) — \(g.blurb)")
                            }
                        }
                        Text(look.layers.compactMap { $0.clip.content.generator?.displayName }.joined(separator: " + "))
                            .font(Theme.ui(9.5, .semibold)).foregroundStyle(Theme.textFaint).lineLimit(1)
                    }
                }
            }
            HStack(spacing: 6) {
                Button { model.applyLook(look, toColumn: targetColumn) } label: {
                    Label("Apply to col \(Bank.slot(ofColumn: targetColumn) + 1)", systemImage: "square.stack.3d.down.right")
                }
                .buttonStyle(ChipButtonStyle(height: 26, fill: true))
                .help("Fill column \(Bank.slot(ofColumn: targetColumn) + 1) with this look (pick the column above)")
                Button { model.applyLookAndPlay(look) } label: { Label("Apply & Play", systemImage: "play.fill") }
                    .buttonStyle(ChipButtonStyle(color: Theme.accent, isOn: true, height: 26, fill: true))
                    .help("Apply to column \(Bank.slot(ofColumn: model.playColumn(for: look)) + 1) and trigger it now")
                Button { model.useBPMRange(of: look) } label: { Label("BPM", systemImage: "metronome") }
                    .buttonStyle(ChipButtonStyle(color: Theme.green, isOn: inRange, height: 26))
                    .help("Set the tempo tracker's range to \(Int(look.bpmMin))–\(Int(look.bpmMax)) BPM")
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: Theme.corner, style: .continuous).fill(Theme.panel))
        .overlay(RoundedRectangle(cornerRadius: Theme.corner, style: .continuous)
            .strokeBorder(appliedColumns.isEmpty ? Theme.stroke : Theme.soft.opacity(0.5)))
    }
}

/// Two-hue swatch that respects the look's darkness (brightness, vignette,
/// saturation, intensity) so Tech House reads dark and Techno reads grey.
struct LookSwatch: View {
    let look: GenreLook

    var body: some View {
        let base = look.layers.first?.clip.params ?? GeneratorParams()
        let top = look.layers.dropFirst().first?.clip.params ?? base
        let sat = Double(base.saturation)
        let lum = max(0.12, Double(look.fx.brightness) * (1 - 0.55 * Double(look.fx.vignette)) * (0.45 + 0.55 * Double(base.intensity)))
        let k = look.layers.first?.clip.content.generator?.artworkBrightness ?? 1
        ZStack {
            LinearGradient(colors: [Theme.hue(base.hue1, s: 0.85 * sat, b: 0.85 * lum * k),
                                    Theme.hue(base.hue2, s: 0.9 * sat, b: 0.55 * lum * k)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            RadialGradient(colors: [Theme.hue(top.hue1, s: 0.7 * Double(top.saturation), b: lum).opacity(0.55), .clear],
                           center: .center, startRadius: 0, endRadius: 40)
            RadialGradient(colors: [.clear, .black.opacity(0.25 + 0.7 * Double(look.fx.vignette))],
                           center: .center, startRadius: 12, endRadius: 58)
            if let g = look.layers.last?.clip.content.generator {
                Image(systemName: g.symbolName)
                    .font(Theme.ui(20, .semibold))
                    .foregroundStyle(.white.opacity(0.35 + 0.5 * lum))
            }
        }
    }
}
