import SwiftUI
import PulseCore

/// Colours and metrics for the booth-dark control surface.
public enum Theme {
    // Surfaces
    static let background = Color(red: 0.035, green: 0.039, blue: 0.051)
    static let panel = Color(red: 0.067, green: 0.075, blue: 0.094)
    static let panelRaised = Color(red: 0.094, green: 0.104, blue: 0.130)
    static let well = Color(red: 0.027, green: 0.030, blue: 0.040)
    static let stroke = Color.white.opacity(0.075)
    static let strokeStrong = Color.white.opacity(0.16)

    // Text
    static let text = Color.white.opacity(0.93)
    static let textDim = Color.white.opacity(0.58)
    static let textFaint = Color.white.opacity(0.34)

    // Accents
    static let accent = Color(red: 0.10, green: 0.86, blue: 0.95)      // cyan
    static let hot = Color(red: 1.00, green: 0.18, blue: 0.47)         // magenta
    static let amber = Color(red: 1.00, green: 0.70, blue: 0.16)       // lights
    static let green = Color(red: 0.24, green: 0.88, blue: 0.55)
    static let red = Color(red: 1.00, green: 0.27, blue: 0.27)
    static let violet = Color(red: 0.60, green: 0.45, blue: 1.00)

    static let corner: CGFloat = 8
    static let smallCorner: CGFloat = 5

    static func hue(_ h: Float, s: Double = 0.85, b: Double = 1) -> Color {
        Color(hue: Double(h).truncatingRemainder(dividingBy: 1), saturation: s, brightness: b)
    }

    static let hueGradient = LinearGradient(
        colors: stride(from: 0.0, through: 1.0, by: 1.0 / 12).map { Color(hue: $0, saturation: 0.9, brightness: 1) },
        startPoint: .leading, endPoint: .trailing)
}

// MARK: - Panel container

struct Panel<Content: View, Accessory: View>: View {
    let title: String
    var systemImage: String? = nil
    @ViewBuilder var accessory: () -> Accessory
    @ViewBuilder var content: () -> Content

    init(_ title: String, systemImage: String? = nil,
         @ViewBuilder accessory: @escaping () -> Accessory,
         @ViewBuilder content: @escaping () -> Content) {
        self.title = title
        self.systemImage = systemImage
        self.accessory = accessory
        self.content = content
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                if let systemImage {
                    Image(systemName: systemImage).font(.system(size: 11, weight: .bold)).foregroundStyle(Theme.accent)
                }
                Text(title.uppercased())
                    .font(.system(size: 11, weight: .heavy))
                    .tracking(1.2)
                    .foregroundStyle(Theme.textDim)
                Spacer(minLength: 4)
                accessory()
            }
            content()
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: Theme.corner, style: .continuous)
                .fill(Theme.panel)
                .shadow(color: .black.opacity(0.45), radius: 6, y: 2)
        )
        .overlay(RoundedRectangle(cornerRadius: Theme.corner, style: .continuous).strokeBorder(Theme.stroke))
    }
}

extension Panel where Accessory == EmptyView {
    init(_ title: String, systemImage: String? = nil, @ViewBuilder content: @escaping () -> Content) {
        self.init(title, systemImage: systemImage, accessory: { EmptyView() }, content: content)
    }
}

struct SubHeader: View {
    let title: String
    var body: some View {
        Text(title.uppercased())
            .font(.system(size: 9.5, weight: .bold))
            .tracking(1.0)
            .foregroundStyle(Theme.textFaint)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 2)
    }
}

// MARK: - Bar slider

/// A wide, easy-to-grab value bar: label on the left, value on the right,
/// click anywhere to jump, drag to adjust, double-click to reset.
struct BarSlider: View {
    let label: String
    @Binding var value: Double
    var range: ClosedRange<Double> = 0...1
    var defaultValue: Double? = nil
    var color: Color = Theme.accent
    var format: (Double) -> String = { String(format: "%.2f", $0) }
    var height: CGFloat = 24
    /// Draw the fill from the middle (for bipolar ranges like pan).
    var bipolar: Bool = false

    var body: some View {
        GeometryReader { geo in
            let w = max(geo.size.width, 1)
            let span = max(range.upperBound - range.lowerBound, 1e-9)
            let frac = CGFloat((min(max(value, range.lowerBound), range.upperBound) - range.lowerBound) / span)
            let zeroFrac = CGFloat((min(max(0, range.lowerBound), range.upperBound) - range.lowerBound) / span)
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: Theme.smallCorner, style: .continuous).fill(Theme.well)
                if bipolar {
                    let a = min(frac, zeroFrac), b = max(frac, zeroFrac)
                    Rectangle()
                        .fill(color.opacity(0.55))
                        .frame(width: max(2, (b - a) * w))
                        .offset(x: a * w)
                } else {
                    Rectangle()
                        .fill(LinearGradient(colors: [color.opacity(0.35), color.opacity(0.75)],
                                             startPoint: .leading, endPoint: .trailing))
                        .frame(width: frac * w)
                }
                Rectangle().fill(color).frame(width: 2).offset(x: min(max(frac * w - 1, 0), w - 2))
                HStack {
                    Text(label)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Theme.text)
                    Spacer(minLength: 4)
                    Text(format(value))
                        .font(.system(size: 11, weight: .medium).monospacedDigit())
                        .foregroundStyle(Theme.textDim)
                }
                .padding(.horizontal, 8)
                .allowsHitTesting(false)
            }
            .clipShape(RoundedRectangle(cornerRadius: Theme.smallCorner, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Theme.smallCorner, style: .continuous).strokeBorder(Theme.stroke))
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { g in
                        let f = min(max(g.location.x / w, 0), 1)
                        value = range.lowerBound + Double(f) * span
                    }
            )
            .simultaneousGesture(TapGesture(count: 2).onEnded {
                if let d = defaultValue { value = d }
            })
        }
        .frame(height: height)
        .help(defaultValue != nil ? "\(label) — double-click to reset" : label)
    }
}

extension BarSlider {
    init(_ label: String, value: Binding<Double>, range: ClosedRange<Double> = 0...1, defaultValue: Double? = nil,
         color: Color = Theme.accent, bipolar: Bool = false, height: CGFloat = 24,
         format: @escaping (Double) -> String = { String(format: "%.2f", $0) }) {
        self.label = label
        self._value = value
        self.range = range
        self.defaultValue = defaultValue
        self.color = color
        self.format = format
        self.height = height
        self.bipolar = bipolar
    }

    /// Float-binding convenience.
    init(_ label: String, value: Binding<Float>, range: ClosedRange<Double> = 0...1, defaultValue: Double? = nil,
         color: Color = Theme.accent, bipolar: Bool = false, format: @escaping (Double) -> String = { String(format: "%.2f", $0) }) {
        self.label = label
        self._value = Binding(get: { Double(value.wrappedValue) }, set: { value.wrappedValue = Float($0) })
        self.range = range
        self.defaultValue = defaultValue
        self.color = color
        self.format = format
        self.bipolar = bipolar
    }

    nonisolated static func percent(_ v: Double) -> String { "\(Int((v * 100).rounded()))%" }
}

// MARK: - Hue bar

struct HueBar: View {
    let label: String
    @Binding var hue: Float
    /// The clip's saturation (0 = monochrome), so the swatch shows what the generator will really output.
    var saturation: Float = 1

    private var swatch: Color { Theme.hue(hue, s: 0.85 * Double(max(0, min(1, saturation)))) }

    var body: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(swatch)
                .frame(width: 18, height: 18)
                .overlay(Circle().strokeBorder(.white.opacity(0.5), lineWidth: 1))
                .shadow(color: swatch.opacity(0.7), radius: 5)
            GeometryReader { geo in
                let w = max(geo.size.width, 1)
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: Theme.smallCorner).fill(Theme.hueGradient).opacity(0.9)
                    RoundedRectangle(cornerRadius: 3)
                        .strokeBorder(.white, lineWidth: 2)
                        .background(RoundedRectangle(cornerRadius: 3).fill(swatch))
                        .frame(width: 10)
                        .offset(x: min(max(CGFloat(hue) * w - 5, 0), w - 10))
                        .shadow(color: .black.opacity(0.6), radius: 2)
                    Text(label)
                        .font(.system(size: 10.5, weight: .bold))
                        .foregroundStyle(.black.opacity(0.7))
                        .padding(.leading, 8)
                        .allowsHitTesting(false)
                }
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0).onChanged { g in
                    hue = Float(min(max(g.location.x / w, 0), 1))
                })
            }
            .frame(height: 22)
        }
    }
}

// MARK: - Pill picker

struct PillPicker<T: Hashable>: View {
    let options: [(T, String)]
    @Binding var selection: T
    var color: Color = Theme.accent
    var height: CGFloat = 24

    var body: some View {
        HStack(spacing: 2) {
            ForEach(Array(options.enumerated()), id: \.offset) { _, opt in
                let on = opt.0 == selection
                Button { selection = opt.0 } label: {
                    Text(opt.1)
                        .font(.system(size: 11, weight: on ? .bold : .medium).monospacedDigit())
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .frame(maxWidth: .infinity, minHeight: height)
                        .foregroundStyle(on ? Color.black : Theme.textDim)
                        .background(
                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .fill(on ? color : Color.white.opacity(0.04))
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(2)
        .background(RoundedRectangle(cornerRadius: Theme.smallCorner, style: .continuous).fill(Theme.well))
        .overlay(RoundedRectangle(cornerRadius: Theme.smallCorner, style: .continuous).strokeBorder(Theme.stroke))
    }
}

/// Label + pill picker on one row.
struct LabeledPills<T: Hashable>: View {
    let label: String
    let options: [(T, String)]
    @Binding var selection: T
    var color: Color = Theme.accent
    var labelWidth: CGFloat = 78

    var body: some View {
        HStack(spacing: 8) {
            Text(label)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Theme.textDim)
                .frame(width: labelWidth, alignment: .leading)
            PillPicker(options: options, selection: $selection, color: color)
        }
    }
}

// MARK: - Buttons

struct ChipButtonStyle: ButtonStyle {
    var color: Color = Theme.accent
    var isOn: Bool = false
    var minWidth: CGFloat = 0
    var height: CGFloat = 26
    var fontSize: CGFloat = 11.5
    /// Stretch to the proposed width (otherwise hug the title).
    var fill: Bool = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: fontSize, weight: .bold))
            .lineLimit(1)
            .fixedSize(horizontal: !fill, vertical: false)
            .frame(maxWidth: fill ? .infinity : nil)
            .foregroundStyle(isOn ? Color.black : Theme.text)
            .padding(.horizontal, 9)
            .frame(minWidth: minWidth, minHeight: height)
            .background(
                RoundedRectangle(cornerRadius: Theme.smallCorner, style: .continuous)
                    .fill(isOn ? color : Theme.panelRaised)
                    .brightness(configuration.isPressed ? 0.15 : 0)
            )
            .overlay(
                RoundedRectangle(cornerRadius: Theme.smallCorner, style: .continuous)
                    .strokeBorder(isOn ? color.opacity(0.9) : Theme.strokeStrong.opacity(0.6))
            )
            .shadow(color: isOn ? color.opacity(0.45) : .clear, radius: 6)
            .contentShape(Rectangle())
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
    }
}

struct ChipToggle: View {
    let title: String
    @Binding var isOn: Bool
    var color: Color = Theme.accent
    var systemImage: String? = nil
    var minWidth: CGFloat = 0

    var body: some View {
        Button { isOn.toggle() } label: {
            HStack(spacing: 4) {
                if let systemImage { Image(systemName: systemImage) }
                Text(title)
            }
        }
        .buttonStyle(ChipButtonStyle(color: color, isOn: isOn, minWidth: minWidth))
    }
}

/// Plain dark text field with a label.
struct FieldRow<Field: View>: View {
    let label: String
    var labelWidth: CGFloat = 78
    @ViewBuilder var field: () -> Field
    var body: some View {
        HStack(spacing: 8) {
            Text(label)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Theme.textDim)
                .frame(width: labelWidth, alignment: .leading)
            field()
        }
    }
}

struct DarkFieldStyle: ViewModifier {
    func body(content: Content) -> some View {
        content
            .textFieldStyle(.plain)
            .font(.system(size: 12, weight: .medium).monospacedDigit())
            .padding(.horizontal, 7)
            .frame(height: 24)
            .background(RoundedRectangle(cornerRadius: Theme.smallCorner).fill(Theme.well))
            .overlay(RoundedRectangle(cornerRadius: Theme.smallCorner).strokeBorder(Theme.strokeStrong.opacity(0.6)))
    }
}

extension View {
    func darkField() -> some View { modifier(DarkFieldStyle()) }
}

/// Menu-style dropdown with dark chrome.
struct DarkMenu<Content: View>: View {
    let title: String
    var systemImage: String? = nil
    var width: CGFloat? = nil
    /// Fill the available width instead of hugging the title.
    var flexible: Bool = false
    @ViewBuilder var content: () -> Content

    var body: some View {
        Menu {
            content()
        } label: {
            HStack(spacing: 5) {
                if let systemImage { Image(systemName: systemImage).foregroundStyle(Theme.accent) }
                Text(title).lineLimit(1)
                Spacer(minLength: 2)
                Image(systemName: "chevron.up.chevron.down").font(.system(size: 9, weight: .bold)).foregroundStyle(Theme.textFaint)
            }
            .font(.system(size: 11.5, weight: .semibold))
            .foregroundStyle(Theme.text)
            .padding(.horizontal, 8)
            .frame(width: width, height: 26)
            .frame(maxWidth: flexible ? .infinity : nil)
            .background(RoundedRectangle(cornerRadius: Theme.smallCorner).fill(Theme.panelRaised))
            .overlay(RoundedRectangle(cornerRadius: Theme.smallCorner).strokeBorder(Theme.strokeStrong.opacity(0.6)))
            .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize(horizontal: width == nil && !flexible, vertical: true)
    }
}

// MARK: - Generator styling

extension GeneratorKind {
    public var symbolName: String {
        switch self {
        case .tunnel: "target"
        case .lasers: "rays"
        case .plasma: "drop.fill"
        case .strobeGrid: "square.grid.3x3.fill"
        case .beatRings: "dot.radiowaves.left.and.right"
        case .warpStars: "sparkles"
        case .spectrum: "waveform"
        case .scanlines: "line.3.horizontal"
        case .colorFlash: "bolt.fill"
        case .lightWash: "lightbulb.fill"
        case .lightStrobe: "bolt.circle.fill"
        case .lightChase: "chevron.right.2"
        case .lightSweep: "rectangle.split.3x1.fill"
        case .lightBlinder: "sun.max.fill"
        case .smoke: "smoke.fill"
        case .minimalPulse: "waveform.path.ecg"
        case .wobble: "water.waves"
        case .glitchBlocks: "squareshape.split.3x3"
        case .hexGrid: "hexagon.fill"
        case .voronoi: "circle.hexagongrid.fill"
        case .oscilloscope: "waveform.path"
        case .synthGrid: "sun.horizon.fill"
        case .particles: "burst.fill"
        case .fractal: "camera.aperture"
        case .prism: "rainbow"
        case .aurora: "wind"
        case .metaballs: "bubbles.and.sparkles.fill"
        case .lightning: "bolt.horizontal.fill"
        case .terrain: "mountain.2.fill"
        case .digitalRain: "cloud.rain.fill"
        case .sunburst: "sun.dust.fill"
        case .liquidMetal: "humidity.fill"
        case .ink: "paintbrush.pointed.fill"
        case .dotMatrix: "circle.grid.3x3.fill"
        case .wireframe: "cube.transparent"
        case .slashBars: "line.diagonal"
        case .scribbleSphere: "scribble.variable"
        case .boxTunnel: "square.stack.3d.forward.dottedline"
        case .moire: "circle.circle"
        case .barcode: "barcode"
        case .opWaves: "water.waves"
        case .crossGrid: "plus.square.on.square"
        }
    }

    /// Where a generator lives in the "Add generator" menus.
    public enum MenuGroup: String, CaseIterable, Sendable { case visuals = "Visuals", genre = "Genre", techno = "Techno", lights = "Lights" }

    public var menuGroup: MenuGroup {
        switch self {
        case .lightWash, .lightStrobe, .lightChase, .lightSweep, .lightBlinder: .lights
        case .dotMatrix, .wireframe, .slashBars, .scribbleSphere,
             .boxTunnel, .moire, .barcode, .opWaves, .crossGrid: .techno
        case .smoke, .minimalPulse, .wobble, .glitchBlocks, .hexGrid, .voronoi, .oscilloscope, .synthGrid,
             .particles, .fractal, .prism, .aurora, .digitalRain, .ink: .genre
        case .tunnel, .lasers, .plasma, .strobeGrid, .beatRings, .warpStars, .spectrum, .scanlines, .colorFlash,
             .metaballs, .lightning, .terrain, .sunburst, .liquidMetal: .visuals
        }
    }

    /// Monochrome techno toolkit (black & white tile art).
    public var isTechno: Bool { menuGroup == .techno }

    public static func group(_ g: MenuGroup) -> [GeneratorKind] { allCases.filter { $0.menuGroup == g } }

    /// Genre-flavoured generators (GENRE badge, "Genre" menu).
    var isGenre: Bool { menuGroup == .genre }

    /// Menu groups.
    static var classicVisuals: [GeneratorKind] { group(.visuals) }
    static var genre: [GeneratorKind] { group(.genre) }
    static var techno: [GeneratorKind] { group(.techno) }

    /// Artwork brightness: dark/minimal generators should look dark in the grid.
    var artworkBrightness: Double {
        switch self {
        case .smoke, .minimalPulse, .ink: 0.45
        case .voronoi, .prism: 0.75
        default: 1
        }
    }
}

/// Button title with a small keyboard-shortcut hint.
struct KeyCapLabel: View {
    let title: String
    let key: String
    var body: some View {
        HStack(spacing: 4) {
            Text(title)
            Text(key)
                .font(.system(size: 8.5, weight: .heavy).monospaced())
                .padding(.horizontal, 3).padding(.vertical, 0.5)
                .overlay(RoundedRectangle(cornerRadius: 2.5).strokeBorder(lineWidth: 1).opacity(0.55))
                .opacity(0.75)
        }
    }
}
