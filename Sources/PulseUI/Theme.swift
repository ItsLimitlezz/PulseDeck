import SwiftUI
import AppKit
import PulseCore

/// The LIMITLEZZ design system, applied to a booth-dark control surface: near-black ground, cyan does most of the
/// talking, magenta means "on air", everything is square-edged and flat. Green, amber and red stay functional.
public enum Theme {
    // Surfaces
    static let background = hex(0x04070C)     // void
    static let panel = hex(0x08111A)          // surface
    static let panelRaised = hex(0x0E1E29)    // surface-raised, a step lighter so buttons read as buttons
    static let well = hex(0x04070C)
    static let gridLine = hex(0x0B1821)
    static let stroke = hex(0x1A2127)         // line
    static let strokeStrong = hex(0x2C3843)   // line-strong

    // Text
    static let text = hex(0xF2FBFF)           // ink
    static let textDim = hex(0x8BA3AF)        // ink-muted
    static let textFaint = hex(0x6E8592)
    /// Label on a cyan, magenta, amber or green fill. Never white.
    static let onAccent = hex(0x04070C)

    // Accents
    static let accent = hex(0x39E7FF)         // cyan
    static let hot = hex(0xFF00B8)            // magenta: on air, beat one, drops
    static let soft = hex(0xB9C6CE)           // ink-body: secondary controls
    static let amber = hex(0xFFB52E)          // lights, warnings
    static let green = hex(0x23D161)
    static let red = hex(0xFF3B3B)

    static let corner: CGFloat = 4
    static let smallCorner: CGFloat = 0

    static func hex(_ v: UInt32) -> Color {
        Color(.sRGB, red: Double(v >> 16 & 255) / 255, green: Double(v >> 8 & 255) / 255, blue: Double(v & 255) / 255)
    }

    // MARK: Type
    // The fonts ship in the app bundle (Info.plist, ATSApplicationFontsPath). Run outside the bundle, everything
    // falls back to the system font.

    enum Face: String {
        case display = "ChakraPetch-Bold"
        case ui = "SpaceGroteskLight-Medium", uiBold = "SpaceGroteskLight-Bold"
        case mono = "SpaceMono-Regular", monoBold = "SpaceMono-Bold"

        var isInstalled: Bool { NSFont(name: rawValue, size: 12) != nil }
    }

    private static let hasFonts = Face.display.isInstalled && Face.ui.isInstalled && Face.mono.isInstalled

    /// Controls and copy (Space Grotesk; semibold and lighter use Medium, heavier uses Bold).
    static func ui(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        guard hasFonts else { return .system(size: size, weight: weight) }
        let bold = [Font.Weight.bold, .heavy, .black].contains(weight)
        return .custom((bold ? Face.uiBold : .ui).rawValue, fixedSize: size)
    }

    /// Panel titles and headlines (Chakra Petch Bold). Uppercase.
    static func display(_ size: CGFloat) -> Font {
        hasFonts ? .custom(Face.display.rawValue, fixedSize: size) : .system(size: size, weight: .heavy)
    }

    /// Readouts, eyebrows and key caps (Space Mono).
    static func mono(_ size: CGFloat, bold: Bool = false) -> Font {
        hasFonts ? .custom((bold ? Face.monoBold : .mono).rawValue, fixedSize: size)
                 : .system(size: size, weight: bold ? .bold : .regular, design: .monospaced)
    }

    /// The same faces for the AppKit-drawn meters.
    static func nsFont(_ face: Face, _ size: CGFloat) -> NSFont {
        NSFont(name: face.rawValue, size: size) ?? .monospacedDigitSystemFont(ofSize: size, weight: .bold)
    }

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
                Rectangle().fill(Theme.accent).frame(width: 3, height: 11)
                Text(title.uppercased())
                    .font(Theme.display(13))
                    .tracking(0.3)
                    .foregroundStyle(Theme.text)
                    .lineLimit(1)
                Spacer(minLength: 4)
                accessory()
            }
            content()
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: Theme.corner, style: .continuous)
                .fill(Theme.panel)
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
            .font(Theme.mono(9.5))
            .tracking(1.6)
            .foregroundStyle(Theme.textDim)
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
                        .fill(color.opacity(0.32))
                        .frame(width: max(2, (b - a) * w))
                        .offset(x: a * w)
                } else {
                    Rectangle()
                        .fill(color.opacity(0.32))
                        .frame(width: frac * w)
                }
                Rectangle().fill(color).frame(width: 2).offset(x: min(max(frac * w - 1, 0), w - 2))
                HStack(spacing: 0) {
                    Text(label)
                        .font(Theme.ui(11, .semibold))
                        .foregroundStyle(Theme.text)
                        .lineLimit(1).minimumScaleFactor(0.75)
                    Spacer(minLength: label.isEmpty ? 0 : 4)
                    Text(format(value))
                        .font(Theme.mono(10.5))
                        .foregroundStyle(Theme.text)
                        .fixedSize()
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
            GeometryReader { geo in
                let w = max(geo.size.width, 1)
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: Theme.smallCorner).fill(Theme.hueGradient).opacity(0.9)
                    RoundedRectangle(cornerRadius: Theme.smallCorner)
                        .strokeBorder(.white, lineWidth: 2)
                        .background(RoundedRectangle(cornerRadius: Theme.smallCorner).fill(swatch))
                        .frame(width: 10)
                        .offset(x: min(max(CGFloat(hue) * w - 5, 0), w - 10))
                        .shadow(color: .black.opacity(0.6), radius: 2)
                    Text(label)
                        .font(Theme.ui(10.5, .bold))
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
                        .font(Theme.ui(11, on ? .bold : .medium).monospacedDigit())
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .frame(maxWidth: .infinity, minHeight: height)
                        .foregroundStyle(on ? Theme.onAccent : Theme.textDim)
                        .background(
                            RoundedRectangle(cornerRadius: Theme.smallCorner, style: .continuous)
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
                .font(Theme.ui(11, .semibold))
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
            .font(Theme.ui(fontSize, .bold))
            .lineLimit(1)
            .minimumScaleFactor(fill ? 0.75 : 1)
            .fixedSize(horizontal: !fill, vertical: false)
            .frame(maxWidth: fill ? .infinity : nil)
            .foregroundStyle(isOn ? Theme.onAccent : Theme.text)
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
                .font(Theme.ui(11, .semibold))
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
            .font(Theme.ui(12, .medium).monospacedDigit())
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
                Image(systemName: "chevron.up.chevron.down").font(Theme.ui(9, .bold)).foregroundStyle(Theme.textFaint)
            }
            .font(Theme.ui(11.5, .semibold))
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
                .font(Theme.mono(8.5, bold: true))
                .padding(.horizontal, 3).padding(.vertical, 0.5)
                .overlay(RoundedRectangle(cornerRadius: Theme.smallCorner).strokeBorder(lineWidth: 1).opacity(0.55))
                .opacity(0.75)
        }
    }
}
