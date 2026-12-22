import SwiftUI
import PulseCore

/// Master FX groups. Each knows which `FXSettings` fields it owns so the panel
/// can show an "active" dot and reset just that group.
public enum FXGroup: String, CaseIterable, Sendable, Identifiable {
    case motion, geometry, stylize, colour
    public var id: String { rawValue }

    var title: String {
        switch self {
        case .motion: "Motion"
        case .geometry: "Geometry"
        case .stylize: "Stylize"
        case .colour: "Colour"
        }
    }

    /// The solid block behind the title while the group is on. Neighbours alternate.
    var color: Color {
        switch self {
        case .motion, .stylize: Theme.accent
        case .geometry, .colour: Theme.hot
        }
    }

    /// Resets this group's fields to defaults (brightness is kept: it is the master fader).
    public func reset(_ fx: inout FXSettings) {
        let d = FXSettings()
        switch self {
        case .motion:
            fx.zoomPulse = d.zoomPulse; fx.pump = d.pump; fx.trails = d.trails; fx.glitch = d.glitch
            fx.rgbSplit = d.rgbSplit; fx.strobe = d.strobe; fx.invertEveryBeats = d.invertEveryBeats
            fx.shake = d.shake; fx.ripple = d.ripple; fx.radialBlur = d.radialBlur; fx.swirl = d.swirl; fx.fisheye = d.fisheye
        case .geometry:
            fx.kaleidoSegments = d.kaleidoSegments; fx.mirror = d.mirror; fx.tile = d.tile
        case .stylize:
            fx.edgeGlow = d.edgeGlow; fx.pixelate = d.pixelate; fx.posterize = d.posterize; fx.halftone = d.halftone
            fx.pixelSort = d.pixelSort; fx.vhs = d.vhs; fx.filmGrain = d.filmGrain; fx.bloom = d.bloom
        case .colour:
            fx.hueShift = d.hueShift; fx.hueSpinPerBar = d.hueSpinPerBar; fx.desaturate = d.desaturate
            fx.contrast = d.contrast; fx.duotone = d.duotone; fx.duotoneHue1 = d.duotoneHue1; fx.duotoneHue2 = d.duotoneHue2
            fx.vignette = d.vignette
        }
    }

    /// True when any field of the group differs from its default.
    public func isActive(_ fx: FXSettings) -> Bool {
        var f = fx
        reset(&f)
        return f != fx
    }
}

struct FXPanel: View {
    @Bindable var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            PresetGrid(model: model)
            HStack {
                Text("Master FX").font(Theme.panelTitle).foregroundStyle(Theme.text).padding(.leading, 12)
                Spacer()
                Button(model.fxCollapsedGroups.count == FXGroup.allCases.count ? "Expand all" : "Collapse all") {
                    model.fxCollapsedGroups = model.fxCollapsedGroups.count == FXGroup.allCases.count
                        ? [] : Set(FXGroup.allCases.map(\.rawValue))
                }
                .buttonStyle(ChipButtonStyle(height: 24))
                Button("Reset all") { model.applyFXPreset(FXPreset.all[0]) }
                    .buttonStyle(ChipButtonStyle(height: 24))
            }
            ForEach(FXGroup.allCases) { g in
                FXGroupSection(model: model, group: g)
            }
        }
    }
}

// MARK: - Presets

private struct PresetGrid: View {
    @Bindable var model: AppModel

    var body: some View {
        let active = model.matchingFXPresetName
        let q = model.fxPresetFilter.trimmingCharacters(in: .whitespaces).lowercased()
        let list = FXPreset.all.filter { q.isEmpty || $0.name.lowercased().contains(q) }
        Panel("FX presets", systemImage: "wand.and.stars", tone: .hot) {
            Text(list.count == FXPreset.all.count ? "\(list.count)" : "\(list.count) of \(FXPreset.all.count)")
                .font(Theme.label).foregroundStyle(Theme.onAccent)
        } content: {
            VStack(spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass").font(Theme.ui(11, .semibold)).foregroundStyle(Theme.textDim)
                    TextField("Filter presets", text: $model.fxPresetFilter)
                        .textFieldStyle(.plain)
                        .font(Theme.ui(12))
                    if !model.fxPresetFilter.isEmpty {
                        Button { model.fxPresetFilter = "" } label: { Image(systemName: "xmark.circle.fill") }
                            .buttonStyle(.plain).foregroundStyle(Theme.textFaint)
                    }
                }
                .padding(.horizontal, 8).frame(height: 26)
                .background(RoundedRectangle(cornerRadius: Theme.smallCorner, style: .continuous).fill(Theme.well))
                .overlay(RoundedRectangle(cornerRadius: Theme.smallCorner, style: .continuous).strokeBorder(Theme.strokeStrong))
                ScrollView(.vertical) {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 88), spacing: 5)], spacing: 5) {
                        ForEach(list) { p in
                            PresetButton(preset: p, isActive: active == p.name) { model.applyFXPreset(p) }
                        }
                    }
                    .padding(.trailing, 2)
                }
                .frame(height: list.count > 12 ? 168 : nil)
                .scrollIndicators(.automatic)
                if list.isEmpty {
                    Text("No preset matches “\(model.fxPresetFilter)”.").font(Theme.ui(11)).foregroundStyle(Theme.textFaint)
                }
            }
        }
    }
}

private struct PresetButton: View {
    let preset: FXPreset
    let isActive: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 5) {
                Text(preset.name).lineLimit(1).minimumScaleFactor(0.75)
                IntensityBar(value: preset.intensity, onDark: !isActive)
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(ChipButtonStyle(isOn: isActive, height: 38, fill: true))
        .help(String(format: "%@ — intensity %.0f%%", preset.name, preset.intensity * 100))
    }
}

/// How hard a preset hits, as five solid blocks: cyan while calm, magenta from half way up.
struct IntensityBar: View {
    let value: Float
    var onDark = true

    var body: some View {
        let on = !onDark ? Theme.onAccent : (value >= 0.5 ? Theme.hot : Theme.accent)
        let off = onDark ? Theme.strokeStrong.opacity(0.5) : Theme.onAccent.opacity(0.25)
        let lit = value <= 0.01 ? 0 : min(5, max(1, Int((value * 5).rounded())))
        HStack(spacing: 2) {
            ForEach(0..<5, id: \.self) { i in
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(i < lit ? on : off)
            }
        }
        .frame(height: 4)
        .padding(.horizontal, 6)
        .accessibilityLabel("Intensity \(Int((value * 100).rounded())) percent")
    }
}

// MARK: - Groups

private struct FXGroupSection: View {
    let model: AppModel
    let group: FXGroup

    var body: some View {
        let collapsed = model.fxCollapsedGroups.contains(group.rawValue)
        let active = group.isActive(model.show.fx)
        // An active group carries a whole colour block, so what is on reads from across the booth.
        let ink = active ? Theme.onAccent : Theme.text
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "chevron.right")
                    .font(Theme.ui(10, .semibold))
                    .rotationEffect(.degrees(collapsed ? 0 : 90))
                    .frame(width: 10)
                Text(group.title).font(Theme.panelTitle)
                Text(active ? summary : "Off").font(Theme.ui(11, .medium)).lineLimit(1)
                    .foregroundStyle(active ? Theme.onAccent : Theme.textDim)
                Spacer(minLength: 4)
                if active {
                    Button("Reset") {
                        var fx = model.show.fx
                        group.reset(&fx)
                        model.show.fx = fx
                    }
                    .buttonStyle(ChipButtonStyle(height: 22, fontSize: 11))
                    .help("Reset the \(group.title.lowercased()) effects")
                }
            }
            .foregroundStyle(ink)
            .padding(.leading, 12).padding(.trailing, 6).frame(height: 34)
            .background(active ? group.color : Theme.panelRaised)
            .contentShape(Rectangle())
            .onTapGesture {
                withAnimation(.snappy(duration: 0.18)) {
                    if collapsed { model.fxCollapsedGroups.remove(group.rawValue) } else { model.fxCollapsedGroups.insert(group.rawValue) }
                }
            }
            if !collapsed {
                VStack(alignment: .leading, spacing: 7) { controls }
                    .padding(.horizontal, 12)
                    .padding(.top, 12)
                    .padding(.bottom, 12)
            }
        }
        .background(Theme.panel)
        .clipShape(RoundedRectangle(cornerRadius: Theme.corner, style: .continuous))
    }

    /// Names of the active effects.
    private var summary: String {
        let fx = model.show.fx, d = FXSettings()
        var n: [String] = []
        switch group {
        case .motion:
            if fx.zoomPulse != d.zoomPulse { n.append("zoom") }; if fx.pump != d.pump { n.append("pump") }
            if fx.trails != d.trails { n.append("trails") }; if fx.glitch != d.glitch { n.append("glitch") }
            if fx.rgbSplit != d.rgbSplit { n.append("RGB") }; if fx.strobe != d.strobe { n.append("strobe") }
            if fx.invertEveryBeats != d.invertEveryBeats { n.append("invert") }; if fx.shake != d.shake { n.append("shake") }
            if fx.ripple != d.ripple { n.append("ripple") }; if fx.radialBlur != d.radialBlur { n.append("radial") }
            if fx.swirl != d.swirl { n.append("swirl") }; if fx.fisheye != d.fisheye { n.append(fx.fisheye > 0 ? "fisheye" : "pinch") }
        case .geometry:
            if fx.kaleidoSegments != 0 { n.append("kaleido \(fx.kaleidoSegments)") }; if fx.mirror != .off { n.append("mirror") }
            if fx.tile > 1 { n.append("tile \(fx.tile)×\(fx.tile)") }
        case .stylize:
            if fx.edgeGlow > 0 { n.append("edges") }; if fx.pixelate > 0 { n.append("pixel") }; if fx.posterize > 0 { n.append("poster") }
            if fx.halftone > 0 { n.append("halftone") }; if fx.pixelSort > 0 { n.append("sort") }; if fx.vhs > 0 { n.append("VHS") }
            if fx.filmGrain > 0 { n.append("grain") }; if fx.bloom > 0 { n.append("bloom") }
        case .colour:
            if fx.hueShift != 0 || fx.hueSpinPerBar != 0 { n.append("hue") }; if fx.desaturate > 0 { n.append("mono") }
            if fx.contrast > 0 { n.append("contrast") }; if fx.duotone > 0 { n.append("duotone") }
            if fx.vignette != d.vignette { n.append("vignette") }
        }
        return n.joined(separator: ", ")
    }

    private func s(_ label: String, _ kp: WritableKeyPath<Show, Float>, _ range: ClosedRange<Double> = 0...1,
                   def: Double = 0, color: Color = Theme.accent, bipolar: Bool = false,
                   format: @escaping (Double) -> String = BarSlider.percent) -> BarSlider {
        BarSlider(label, value: model.binding(kp), range: range, defaultValue: def, color: color, bipolar: bipolar, format: format)
    }

    private func pair<A: View, B: View>(_ a: A, _ b: B) -> some View { HStack(spacing: 8) { a; b } }

    @ViewBuilder private var controls: some View {
        switch group {
        case .motion:
            pair(s("Zoom pulse", \.fx.zoomPulse), s("Pump", \.fx.pump, color: Theme.hot))
            pair(s("Trails", \.fx.trails, 0...0.97), s("Glitch", \.fx.glitch, color: Theme.hot))
            pair(s("RGB split", \.fx.rgbSplit, color: Theme.hot), s("Shake", \.fx.shake, color: Theme.hot))
            pair(s("Ripple", \.fx.ripple), s("Radial blur", \.fx.radialBlur))
            pair(s("Swirl", \.fx.swirl), s("Fisheye", \.fx.fisheye, -1...1, bipolar: true,
                                             format: { abs($0) < 0.005 ? "off" : ($0 > 0 ? "lens " : "pinch ") + BarSlider.percent(abs($0)) }))
            SubHeader(title: "Flashing, held back by the strobe limiter")
            LabeledPills(label: "Strobe", options: StrobeFXRate.allCases.map { ($0, $0.displayName) },
                         selection: model.binding(\.fx.strobe), color: Theme.hot, off: .off)
            LabeledPills(label: "Invert every", options: [(0, "Off"), (1, "1"), (2, "2"), (4, "4"), (8, "8")],
                         selection: model.binding(\.fx.invertEveryBeats), color: Theme.hot, off: 0)
            if !model.show.safety.strobeLimiterEnabled && (model.show.fx.strobe != .off || model.show.fx.invertEveryBeats > 0) {
                NoticeBlock(text: "Strobe limiter is off")
            }
        case .geometry:
            LabeledPills(label: "Kaleido", options: [(0, "Off"), (2, "2"), (3, "3"), (4, "4"), (6, "6"), (8, "8"), (12, "12"), (16, "16")],
                         selection: model.binding(\.fx.kaleidoSegments), off: 0)
            LabeledPills(label: "Mirror", options: MirrorMode.allCases.map { ($0, mirrorName($0)) }, selection: model.binding(\.fx.mirror), off: .off)
            LabeledPills(label: "Tile", options: [(0, "Off"), (2, "2×2"), (3, "3×3"), (4, "4×4")],
                         selection: Binding(get: { model.show.fx.tile <= 1 ? 0 : model.show.fx.tile },
                                            set: { model.show.fx.tile = $0 }), off: 0)
        case .stylize:
            pair(s("Edge glow", \.fx.edgeGlow), s("Bloom", \.fx.bloom))
            pair(s("Pixelate", \.fx.pixelate), s("Posterize", \.fx.posterize))
            pair(s("Halftone", \.fx.halftone), s("Pixel sort", \.fx.pixelSort))
            pair(s("VHS", \.fx.vhs), s("Film grain", \.fx.filmGrain))
        case .colour:
            HStack(spacing: 8) {
                HueShiftBar(value: model.binding(\.fx.hueShift))
                s("Spin / bar", \.fx.hueSpinPerBar, format: { String(format: "%.2f", $0) })
            }
            pair(s("Desaturate", \.fx.desaturate), s("Contrast", \.fx.contrast))
            s("Duotone", \.fx.duotone)
            HStack(spacing: 8) {
                HueBar(label: "Shadows", hue: model.binding(\.fx.duotoneHue1))
                HueBar(label: "Highlights", hue: model.binding(\.fx.duotoneHue2))
            }
            .opacity(model.show.fx.duotone > 0 ? 1 : 0.45)
            pair(s("Vignette", \.fx.vignette, def: 0.2),
                 s("Brightness", \.fx.brightness, 0...2, def: 1))
        }
    }

    private func mirrorName(_ m: MirrorMode) -> String {
        switch m {
        case .off: "Off"
        case .horizontal: "Horiz"
        case .vertical: "Vert"
        case .quad: "Quad"
        }
    }
}

/// Hue shift: the value in a block, then the spectrum.
struct HueShiftBar: View {
    @Binding var value: Float
    var body: some View {
        HStack(spacing: 6) {
            Text("Hue \(Int((value * 360).rounded()))°")
                .font(Theme.label)
                .lineLimit(1)
                .foregroundStyle(value == 0 ? Theme.text : Theme.onHue(value))
                .frame(width: 74, height: 24)
                .background(RoundedRectangle(cornerRadius: Theme.smallCorner, style: .continuous)
                    .fill(value == 0 ? Theme.control : Theme.hue(value)))
            HueTrack(hue: $value)
                .simultaneousGesture(TapGesture(count: 2).onEnded { value = 0 })
        }
        .frame(height: 24)
        .help("Hue shift — double-click the spectrum to reset")
    }
}
