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

    var icon: String {
        switch self {
        case .motion: "waveform.path"
        case .geometry: "square.grid.2x2"
        case .stylize: "paintbrush.pointed"
        case .colour: "paintpalette"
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
                Text("MASTER FX").font(.system(size: 11, weight: .heavy)).tracking(1.2).foregroundStyle(Theme.textDim)
                Spacer()
                Button(model.fxCollapsedGroups.count == FXGroup.allCases.count ? "Expand all" : "Collapse all") {
                    model.fxCollapsedGroups = model.fxCollapsedGroups.count == FXGroup.allCases.count
                        ? [] : Set(FXGroup.allCases.map(\.rawValue))
                }
                .buttonStyle(ChipButtonStyle(height: 22))
                Button("Reset all") { model.applyFXPreset(FXPreset.all[0]) }
                    .buttonStyle(ChipButtonStyle(color: Theme.hot, height: 22))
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
        Panel("FX presets", systemImage: "wand.and.stars") {
            Text("\(list.count)/\(FXPreset.all.count)").font(.system(size: 10, weight: .semibold).monospacedDigit())
                .foregroundStyle(Theme.textFaint)
        } content: {
            VStack(spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass").font(.system(size: 11, weight: .bold)).foregroundStyle(Theme.textFaint)
                    TextField("Filter presets", text: $model.fxPresetFilter)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12))
                    if !model.fxPresetFilter.isEmpty {
                        Button { model.fxPresetFilter = "" } label: { Image(systemName: "xmark.circle.fill") }
                            .buttonStyle(.plain).foregroundStyle(Theme.textFaint)
                    }
                }
                .padding(.horizontal, 8).frame(height: 26)
                .background(RoundedRectangle(cornerRadius: Theme.smallCorner).fill(Theme.well))
                .overlay(RoundedRectangle(cornerRadius: Theme.smallCorner).strokeBorder(Theme.strokeStrong.opacity(0.6)))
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
                    Text("No preset matches “\(model.fxPresetFilter)”.").font(.system(size: 11)).foregroundStyle(Theme.textFaint)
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
            VStack(spacing: 3) {
                Text(preset.name).font(.system(size: 11, weight: .bold)).lineLimit(1).minimumScaleFactor(0.75)
                IntensityBar(value: preset.intensity, onDark: !isActive)
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(ChipButtonStyle(color: Theme.violet, isOn: isActive, height: 34, fill: true))
        .help(String(format: "%@ — intensity %.0f%%", preset.name, preset.intensity * 100))
    }
}

/// Small calm → intense bar.
struct IntensityBar: View {
    let value: Float
    var onDark = true

    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(onDark ? Color.white.opacity(0.1) : Color.black.opacity(0.2))
                Capsule()
                    .fill(LinearGradient(colors: [Theme.green, Theme.amber, Theme.hot], startPoint: .leading, endPoint: .trailing))
                    .frame(width: max(3, g.size.width * CGFloat(min(max(value, 0), 1))))
            }
        }
        .frame(height: 3)
        .padding(.horizontal, 6)
    }
}

// MARK: - Groups

private struct FXGroupSection: View {
    let model: AppModel
    let group: FXGroup

    var body: some View {
        let collapsed = model.fxCollapsedGroups.contains(group.rawValue)
        let active = group.isActive(model.show.fx)
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 7) {
                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .heavy))
                    .foregroundStyle(Theme.textDim)
                    .rotationEffect(.degrees(collapsed ? 0 : 90))
                Image(systemName: group.icon).font(.system(size: 11, weight: .bold)).foregroundStyle(Theme.accent)
                Text(group.title.uppercased()).font(.system(size: 11, weight: .heavy)).tracking(1.1).foregroundStyle(Theme.text)
                if active {
                    Circle().fill(Theme.hot).frame(width: 7, height: 7).shadow(color: Theme.hot, radius: 3)
                        .help("Something in this group is active")
                }
                if collapsed && active {
                    Text(summary).font(.system(size: 10, weight: .medium)).foregroundStyle(Theme.textFaint).lineLimit(1)
                }
                Spacer(minLength: 4)
                if active {
                    Button("Reset group") {
                        var fx = model.show.fx
                        group.reset(&fx)
                        model.show.fx = fx
                    }
                    .buttonStyle(ChipButtonStyle(height: 20, fontSize: 10))
                }
            }
            .padding(.horizontal, 10).frame(height: 34)
            .contentShape(Rectangle())
            .onTapGesture {
                withAnimation(.snappy(duration: 0.18)) {
                    if collapsed { model.fxCollapsedGroups.remove(group.rawValue) } else { model.fxCollapsedGroups.insert(group.rawValue) }
                }
            }
            if !collapsed {
                Rectangle().fill(Theme.stroke).frame(height: 1)
                VStack(alignment: .leading, spacing: 7) { controls }
                    .padding(10)
            }
        }
        .background(RoundedRectangle(cornerRadius: Theme.corner, style: .continuous).fill(Theme.panel))
        .overlay(RoundedRectangle(cornerRadius: Theme.corner, style: .continuous)
            .strokeBorder(active ? Theme.hot.opacity(0.35) : Theme.stroke))
    }

    /// Names of the active effects (for collapsed groups).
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
        return n.joined(separator: " · ")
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
            SubHeader(title: "Flashing (strobe limiter applies)")
            LabeledPills(label: "Strobe", options: StrobeFXRate.allCases.map { ($0, $0.displayName) },
                         selection: model.binding(\.fx.strobe), color: .white)
            LabeledPills(label: "Invert every", options: [(0, "Off"), (1, "1"), (2, "2"), (4, "4"), (8, "8")],
                         selection: model.binding(\.fx.invertEveryBeats), color: .white)
            if !model.show.safety.strobeLimiterEnabled && (model.show.fx.strobe != .off || model.show.fx.invertEveryBeats > 0) {
                Label("Strobe limiter is OFF", systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 11, weight: .bold)).foregroundStyle(Theme.amber)
            }
        case .geometry:
            LabeledPills(label: "Kaleido", options: [(0, "Off"), (2, "2"), (3, "3"), (4, "4"), (6, "6"), (8, "8"), (12, "12"), (16, "16")],
                         selection: model.binding(\.fx.kaleidoSegments))
            LabeledPills(label: "Mirror", options: MirrorMode.allCases.map { ($0, mirrorName($0)) }, selection: model.binding(\.fx.mirror))
            LabeledPills(label: "Tile", options: [(0, "Off"), (2, "2×2"), (3, "3×3"), (4, "4×4")],
                         selection: Binding(get: { model.show.fx.tile <= 1 ? 0 : model.show.fx.tile },
                                            set: { model.show.fx.tile = $0 }))
        case .stylize:
            pair(s("Edge glow", \.fx.edgeGlow, color: Theme.violet), s("Bloom", \.fx.bloom, color: Theme.violet))
            pair(s("Pixelate", \.fx.pixelate, color: Theme.violet), s("Posterize", \.fx.posterize, color: Theme.violet))
            pair(s("Halftone", \.fx.halftone, color: Theme.violet), s("Pixel sort", \.fx.pixelSort, color: Theme.violet))
            pair(s("VHS", \.fx.vhs, color: Theme.violet), s("Film grain", \.fx.filmGrain, color: Theme.violet))
        case .colour:
            HStack(spacing: 8) {
                HueShiftBar(value: model.binding(\.fx.hueShift))
                s("Spin / bar", \.fx.hueSpinPerBar, color: Theme.violet, format: { String(format: "%.2f", $0) })
            }
            pair(s("Desaturate", \.fx.desaturate, color: .white), s("Contrast", \.fx.contrast, color: .white))
            s("Duotone", \.fx.duotone, color: Theme.amber)
            HStack(spacing: 8) {
                HueBar(label: "SHADOWS", hue: model.binding(\.fx.duotoneHue1))
                HueBar(label: "HIGHLIGHTS", hue: model.binding(\.fx.duotoneHue2))
            }
            .opacity(model.show.fx.duotone > 0 ? 1 : 0.45)
            pair(s("Vignette", \.fx.vignette, def: 0.2, color: Theme.textDim),
                 s("Brightness", \.fx.brightness, 0...2, def: 1, color: Theme.text))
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

/// Hue shift over a rainbow track.
struct HueShiftBar: View {
    @Binding var value: Float
    var body: some View {
        GeometryReader { geo in
            let w = max(geo.size.width, 1)
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: Theme.smallCorner).fill(Theme.hueGradient).opacity(0.55)
                Rectangle().fill(.white).frame(width: 2).offset(x: min(max(CGFloat(value) * w - 1, 0), w - 2))
                HStack {
                    Text("Hue shift").font(.system(size: 11, weight: .semibold)).foregroundStyle(.white)
                    Spacer()
                    Text("\(Int((value * 360).rounded()))°").font(.system(size: 11, weight: .medium).monospacedDigit())
                        .foregroundStyle(.white.opacity(0.85))
                }
                .padding(.horizontal, 8)
                .shadow(color: .black, radius: 2)
                .allowsHitTesting(false)
            }
            .clipShape(RoundedRectangle(cornerRadius: Theme.smallCorner))
            .overlay(RoundedRectangle(cornerRadius: Theme.smallCorner).strokeBorder(Theme.stroke))
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { g in value = Float(min(max(g.location.x / w, 0), 1)) })
            .simultaneousGesture(TapGesture(count: 2).onEnded { value = 0 })
        }
        .frame(height: 24)
    }
}
