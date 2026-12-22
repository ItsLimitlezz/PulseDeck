import SwiftUI
import AppKit
import CoreText
import PulseCore

/// The LIMITLEZZ design system, applied to a dense control surface used in the dark: neutral near-black ground,
/// Hanken Grotesk in sentence case, and colour in whole solid blocks.
///
/// - `accent` (cyan): what you choose. The main action, the selection, the triggered column, slider fills.
/// - `hot` (magenta): what is happening. Playing clips, a live output, the running tempo, beat one, drops, flash, the DJ side. It is also PulseDeck's own colour.
///
/// Both belong on every screen: if it looks black, white and gray, it is wrong.
/// - `green`, `amber`, `red`: success, warning, danger. Always beside a word.
///
/// Text and icons on any of those fills are `onAccent`, never white. No glows, gradients or thin coloured edges.
public enum Theme {
    // Surfaces
    static let background = hex(0x0B0C0E)     // void
    static let panel = hex(0x141619)          // surface
    static let panelRaised = hex(0x1C1F23)    // surface-raised: a step up inside a panel
    /// Resting fill of buttons and menus (the system's hover gray, so they read as buttons on every surface).
    static let control = hex(0x262A2F)
    static let controlHover = hex(0x343940)
    /// Slider tracks, fields and empty cells.
    static let well = hex(0x0B0C0E)
    static let stroke = hex(0x262A2F)         // line: decorative hairlines
    static let strokeStrong = hex(0x666E77)   // line-strong: field borders, 3:1

    // Text
    static let text = hex(0xF4F5F6)           // ink
    static let textBody = hex(0xC2C7CC)       // ink-body: copy, unselected options
    static let textDim = hex(0x949BA3)        // ink-muted: labels, metadata
    /// Same as `textDim`: nothing quieter than ink-muted stays readable in a booth.
    static let textFaint = textDim
    /// Text and icons on a cyan, magenta, green, amber, red or `soft` fill. Never white.
    static let onAccent = hex(0x0B0C0E)

    // Colour
    static let accent = hex(0x39E7FF)         // cyan
    static let hot = hex(0xFF00B8)            // magenta, for fills
    static let hotText = hex(0xFF4FCB)        // magenta set as small text
    /// What is on the screens right now: playing cells, their layer and their bank. Choosing things is `accent`.
    static let playing = hot
    /// Neutral solid block: a selected "Off", or a control that is on but not worth a colour.
    static let soft = textBody
    static let green = hex(0x45C98A)          // success
    static let amber = hex(0xE8B04A)          // warning; also the light fixtures
    static let red = hex(0xFF7A70)            // danger

    static let corner: CGFloat = 10           // panels, cards
    static let smallCorner: CGFloat = 6       // buttons, badges, fields, media
    static let innerCorner: CGFloat = 4       // a block inside a 6 pt control

    static func hex(_ v: UInt32) -> Color {
        Color(.sRGB, red: Double(v >> 16 & 255) / 255, green: Double(v >> 8 & 255) / 255, blue: Double(v & 255) / 255)
    }

    // MARK: Type
    // Hanken Grotesk ships in the app bundle (Info.plist, ATSApplicationFontsPath). A binary run from the package
    // folder registers the same files itself; anywhere else everything falls back to the system font.

    enum Face: String, CaseIterable {
        case regular = "HankenGrotesk-Regular", medium = "HankenGrotesk-Medium", semibold = "HankenGrotesk-SemiBold"

        var isInstalled: Bool { NSFont(name: rawValue, size: 12) != nil }
    }

    static let hasFonts: Bool = {
        if Face.allCases.allSatisfy(\.isInstalled) { return true }
        var dir = Bundle.main.executableURL?.resolvingSymlinksInPath().deletingLastPathComponent()
        for _ in 0..<6 {
            guard let d = dir, d.path != "/" else { break }
            let fonts = d.appendingPathComponent("Resources/Fonts")
            let files = Face.allCases.map { fonts.appendingPathComponent($0.rawValue + ".ttf") }
            if files.allSatisfy({ FileManager.default.fileExists(atPath: $0.path) }) {
                for f in files { CTFontManagerRegisterFontsForURL(f as CFURL, .process, nil) }
                break
            }
            dir = d.deletingLastPathComponent()
        }
        return Face.allCases.allSatisfy(\.isInstalled)
    }()

    /// Everything. Three weights: regular for copy, medium for labels and buttons, semibold (and heavier) for titles
    /// and selected items. Hanken's figures are tabular by default.
    static func ui(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        guard hasFonts else { return .system(size: size, weight: weight).monospacedDigit() }
        let face: Face = switch weight {
        case .ultraLight, .thin, .light, .regular: .regular
        case .medium: .medium
        default: .semibold
        }
        return .custom(face.rawValue, fixedSize: size)
    }

    /// Titles and headlines, sentence case.
    static func display(_ size: CGFloat) -> Font { ui(size, .semibold) }

    /// Values and key caps. (The name is from the old look; it is Hanken with tabular figures, not a mono face.)
    static func mono(_ size: CGFloat, bold: Bool = false) -> Font { ui(size, bold ? .semibold : .medium) }

    /// Helper copy under a control.
    static let caption = ui(11)
    /// Labels beside controls, and controls themselves.
    static let label = ui(12, .medium)
    static let panelTitle = ui(14, .semibold)

    /// The same faces for the AppKit-drawn meters.
    static func nsFont(_ face: Face, _ size: CGFloat) -> NSFont {
        if hasFonts, let f = NSFont(name: face.rawValue, size: size) { return f }
        return .monospacedDigitSystemFont(ofSize: size, weight: face == .semibold ? .semibold : (face == .medium ? .medium : .regular))
    }

    static func hue(_ h: Float, s: Double = 0.85, b: Double = 1) -> Color {
        Color(hue: Double(h).truncatingRemainder(dividingBy: 1), saturation: s, brightness: b)
    }

    /// Ink or near-black, whichever reads better on `hue(h, s:)`.
    static func onHue(_ h: Float, s: Double = 0.85) -> Color {
        guard let c = NSColor(hue(h, s: s)).usingColorSpace(.sRGB) else { return onAccent }
        func lin(_ v: CGFloat) -> CGFloat { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        let y = 0.2126 * lin(c.redComponent) + 0.7152 * lin(c.greenComponent) + 0.0722 * lin(c.blueComponent)
        return y > 0.18 ? onAccent : text
    }

    /// The spectrum behind the hue sliders. It is the scale being picked from, not decoration.
    static let hueGradient = LinearGradient(
        colors: stride(from: 0.0, through: 1.0, by: 1.0 / 12).map { Color(hue: $0, saturation: 0.9, brightness: 1) },
        startPoint: .leading, endPoint: .trailing)
}

// MARK: - Panel container

/// The colour of a panel's title block.
enum PanelTone {
    /// No block: the title sits on the panel.
    case plain
    /// Cyan block: this panel edits the current selection, or is the active one.
    case accent
    /// Magenta block: live, or the DJ side (song dynamics, drops).
    case hot
    /// Amber block: something in this panel is set to a risky state (say it in words too).
    case warning

    var fill: Color {
        switch self {
        case .plain: .clear
        case .accent: Theme.accent
        case .hot: Theme.hot
        case .warning: Theme.amber
        }
    }
    /// Title and accessory text on the block.
    var ink: Color { self == .plain ? Theme.text : Theme.onAccent }
}

struct Panel<Content: View, Accessory: View>: View {
    let title: String
    var systemImage: String? = nil
    var tone: PanelTone = .plain
    @ViewBuilder var accessory: () -> Accessory
    @ViewBuilder var content: () -> Content

    init(_ title: String, systemImage: String? = nil, tone: PanelTone = .plain,
         @ViewBuilder accessory: @escaping () -> Accessory,
         @ViewBuilder content: @escaping () -> Content) {
        self.title = title
        self.systemImage = systemImage
        self.tone = tone
        self.accessory = accessory
        self.content = content
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Text(title)
                    .font(Theme.panelTitle)
                    .foregroundStyle(tone.ink)
                    .lineLimit(1)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 4)
                accessory()
            }
            .padding(.horizontal, 12)
            .frame(minHeight: tone == .plain ? 26 : 34)
            .padding(.top, tone == .plain ? 9 : 0)
            .background(tone.fill)
            content()
                .padding(.horizontal, 12)
                .padding(.top, tone == .plain ? 8 : 12)
                .padding(.bottom, 12)
        }
        .background(Theme.panel)
        .clipShape(RoundedRectangle(cornerRadius: Theme.corner, style: .continuous))
    }
}

extension Panel where Accessory == EmptyView {
    init(_ title: String, systemImage: String? = nil, tone: PanelTone = .plain, @ViewBuilder content: @escaping () -> Content) {
        self.init(title, systemImage: systemImage, tone: tone, accessory: { EmptyView() }, content: content)
    }
}

struct SubHeader: View {
    let title: String
    var body: some View {
        Text(title)
            .font(Theme.ui(12, .semibold))
            .foregroundStyle(Theme.textBody)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 6)
            .accessibilityAddTraits(.isHeader)
    }
}

// MARK: - Badges

/// Solid badge with dark text: "Live", "In pool", "Blackout on".
struct Badge: View {
    let text: String
    var color: Color = Theme.accent
    var systemImage: String? = nil
    /// The dot that goes with "Live".
    var dot = false
    /// Dark badge with text in `color`, for use on a colour block.
    var inverted = false

    var body: some View {
        HStack(spacing: 4) {
            if dot { Circle().fill(inverted ? color : Theme.onAccent).frame(width: 6, height: 6) }
            if let systemImage { Image(systemName: systemImage).font(Theme.ui(9, .semibold)) }
            Text(text).font(Theme.ui(11, .semibold)).lineLimit(1)
        }
        .foregroundStyle(inverted ? color : Theme.onAccent)
        .padding(.horizontal, 7)
        .frame(height: 20)
        .background(RoundedRectangle(cornerRadius: Theme.smallCorner, style: .continuous).fill(inverted ? Theme.background : color))
        .fixedSize()
    }
}

/// A coloured dot beside a word, for functional state. `onBlock` puts it on its own dark chip, for use on a colour block.
struct StatusText: View {
    let text: String
    let color: Color
    var onBlock = false

    var body: some View {
        HStack(spacing: 5) {
            Circle().fill(color).frame(width: 7, height: 7)
            Text(text).font(Theme.ui(11, .medium)).foregroundStyle(onBlock ? Theme.text : Theme.textBody).lineLimit(1)
        }
        .padding(.horizontal, onBlock ? 7 : 0)
        .frame(height: 20)
        .background(RoundedRectangle(cornerRadius: Theme.smallCorner, style: .continuous).fill(onBlock ? Theme.background : .clear))
        .fixedSize()
    }
}

/// A warning in a whole block, with dark text.
struct NoticeBlock: View {
    let text: String
    var color: Color = Theme.amber

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 7) {
            Image(systemName: "exclamationmark.triangle.fill").font(Theme.ui(12, .semibold))
            Text(text).font(Theme.ui(12, .medium)).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .foregroundStyle(Theme.onAccent)
        .padding(.horizontal, 10).padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: Theme.smallCorner, style: .continuous).fill(color))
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
            let zeroFrac = bipolar ? CGFloat((min(max(0, range.lowerBound), range.upperBound) - range.lowerBound) / span) : 0
            // At rest a bipolar bar keeps a small block on its centre, so the zero point stays visible.
            let start = min(frac, zeroFrac) * w - (bipolar ? 2 : 0)
            let fill = Rectangle()
                .frame(width: max(0, abs(frac - zeroFrac) * w + (bipolar ? 4 : 0)))
                .offset(x: start)
                .frame(width: w, alignment: .leading)
            let shape = RoundedRectangle(cornerRadius: Theme.smallCorner, style: .continuous)
            ZStack(alignment: .leading) {
                Theme.well
                caption(Theme.text)
                // The filled part is a solid block, with the text over it switched to dark.
                fill.foregroundStyle(color)
                caption(Theme.onAccent).mask(alignment: .leading) { fill }
            }
            .clipShape(shape)
            .overlay(shape.strokeBorder(Theme.stroke))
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
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue(format(value))
        .accessibilityAdjustableAction { dir in
            let step = (range.upperBound - range.lowerBound) / 20
            value = min(max(value + (dir == .increment ? step : -step), range.lowerBound), range.upperBound)
        }
    }

    private func caption(_ color: Color) -> some View {
        HStack(spacing: 0) {
            Text(label)
                .font(Theme.label)
                .lineLimit(1).minimumScaleFactor(0.8)
            Spacer(minLength: label.isEmpty ? 0 : 4)
            Text(format(value))
                .font(Theme.label)
                .fixedSize()
        }
        .foregroundStyle(color)
        .padding(.horizontal, 8)
        .frame(maxHeight: .infinity)
        .allowsHitTesting(false)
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

/// A solid block of the chosen colour carrying the label, then the spectrum to pick from.
struct HueBar: View {
    let label: String
    @Binding var hue: Float
    /// The clip's saturation (0 = monochrome), so the swatch shows what the generator will really output.
    var saturation: Float = 1

    var body: some View {
        let s = 0.85 * Double(max(0, min(1, saturation)))
        HStack(spacing: 6) {
            Text(label)
                .font(Theme.label)
                .lineLimit(1).minimumScaleFactor(0.8)
                .foregroundStyle(Theme.onHue(hue, s: s))
                .padding(.horizontal, 6)
                .frame(width: 74, height: 24)
                .background(RoundedRectangle(cornerRadius: Theme.smallCorner, style: .continuous).fill(Theme.hue(hue, s: s)))
            HueTrack(hue: $hue)
        }
        .frame(height: 24)
    }
}

/// The spectrum with a grab handle.
struct HueTrack: View {
    @Binding var hue: Float

    var body: some View {
        GeometryReader { geo in
            let w = max(geo.size.width, 1)
            let handle = RoundedRectangle(cornerRadius: Theme.innerCorner, style: .continuous)
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: Theme.smallCorner, style: .continuous).fill(Theme.hueGradient)
                handle.fill(Theme.hue(hue))
                    .overlay(handle.strokeBorder(Theme.text, lineWidth: 2.5))
                    .background(handle.inset(by: -1.5).fill(Theme.onAccent))
                    .frame(width: 12)
                    .padding(.vertical, 1.5)
                    .offset(x: min(max(CGFloat(hue) * w - 6, 1.5), w - 13.5))
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { g in
                hue = Float(min(max(g.location.x / w, 0), 1))
            })
        }
    }
}

// MARK: - Pill picker

struct PillPicker<T: Hashable>: View {
    let options: [(T, String)]
    @Binding var selection: T
    var color: Color = Theme.accent
    var height: CGFloat = 24
    /// The option that means "nothing": selected, it is a neutral block, so colour always means something is on.
    var off: T? = nil

    var body: some View {
        HStack(spacing: 2) {
            ForEach(Array(options.enumerated()), id: \.offset) { _, opt in
                let on = opt.0 == selection
                Button { selection = opt.0 } label: {
                    Text(opt.1)
                        .font(Theme.ui(12, on ? .semibold : .medium))
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                        .padding(.horizontal, 2)
                        .frame(maxWidth: .infinity, minHeight: height)
                        .foregroundStyle(on ? Theme.onAccent : Theme.textBody)
                        .background(
                            RoundedRectangle(cornerRadius: Theme.innerCorner, style: .continuous)
                                .fill(on ? (opt.0 == off ? Theme.soft : color) : .clear)
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(on ? .isSelected : [])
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
    var off: T? = nil

    var body: some View {
        HStack(spacing: 8) {
            Text(label)
                .font(Theme.label)
                .foregroundStyle(Theme.textDim)
                .frame(width: labelWidth, alignment: .leading)
            PillPicker(options: options, selection: $selection, color: color, off: off)
        }
    }
}

// MARK: - Tabs

/// One row of tabs, each as wide as its word plus an equal share of what is left, so seven of them stay full size
/// in a 352 pt column.
struct TabStrip<T: Hashable>: View {
    let options: [(T, String)]
    @Binding var selection: T
    var height: CGFloat = 28

    var body: some View {
        SharedWidthRow(spacing: 2) {
            ForEach(options, id: \.0) { option in
                let on = option.0 == selection
                Button { selection = option.0 } label: {
                    Text(option.1)
                        .font(Theme.ui(12, on ? .semibold : .medium))
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                        .padding(.horizontal, 5)
                        .frame(maxWidth: .infinity, minHeight: height)
                        .foregroundStyle(on ? Theme.onAccent : Theme.textBody)
                        .background(RoundedRectangle(cornerRadius: Theme.innerCorner, style: .continuous).fill(on ? Theme.accent : .clear))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .padding(2)
        .background(RoundedRectangle(cornerRadius: Theme.smallCorner, style: .continuous).fill(Theme.panel))
    }
}

/// Lays its children side by side at their own widths and shares the spare (or missing) width equally.
private struct SharedWidthRow: Layout {
    var spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
        let natural = sizes.map(\.width).reduce(0, +) + spacing * CGFloat(max(0, subviews.count - 1))
        let width = proposal.width.map { $0.isFinite ? $0 : natural } ?? natural
        return CGSize(width: width, height: sizes.map(\.height).max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard !subviews.isEmpty else { return }
        let widths = subviews.map { $0.sizeThatFits(.unspecified).width }
        let natural = widths.reduce(0, +) + spacing * CGFloat(subviews.count - 1)
        let extra = (bounds.width - natural) / CGFloat(subviews.count)
        var x = bounds.minX
        for (view, width) in zip(subviews, widths) {
            let w = max(0, width + extra)
            view.place(at: CGPoint(x: x, y: bounds.minY), proposal: ProposedViewSize(width: w, height: bounds.height))
            x += w + spacing
        }
    }
}

// MARK: - Buttons

/// Gray at rest; a solid block of `color` with dark text when `isOn`. For a main action pass `isOn: true`.
struct ChipButtonStyle: ButtonStyle {
    var color: Color = Theme.accent
    var isOn: Bool = false
    var minWidth: CGFloat = 0
    var height: CGFloat = 26
    var fontSize: CGFloat = 12
    /// Stretch to the proposed width (otherwise hug the title).
    var fill: Bool = false

    func makeBody(configuration: Configuration) -> some View { Chip(style: self, configuration: configuration) }

    private struct Chip: View {
        let style: ChipButtonStyle
        let configuration: Configuration
        @Environment(\.isEnabled) private var enabled
        @State private var hover = false

        var body: some View {
            let on = style.isOn && enabled
            configuration.label
                .font(Theme.ui(style.fontSize, on ? .semibold : .medium))
                .lineLimit(1)
                .minimumScaleFactor(style.fill ? 0.75 : 1)
                .fixedSize(horizontal: !style.fill, vertical: false)
                .frame(maxWidth: style.fill ? .infinity : nil)
                .foregroundStyle(on ? Theme.onAccent : (enabled ? Theme.text : Theme.textDim))
                .padding(.horizontal, 9)
                .frame(minWidth: style.minWidth, minHeight: style.height)
                .background(
                    RoundedRectangle(cornerRadius: Theme.smallCorner, style: .continuous)
                        .fill(on ? style.color : (hover && enabled ? Theme.controlHover : Theme.control))
                        .opacity(on && hover ? 0.88 : 1)
                        .brightness(configuration.isPressed ? 0.12 : 0)
                )
                .contentShape(Rectangle())
                .scaleEffect(configuration.isPressed ? 0.97 : 1)
                .onHover { hover = $0 }
        }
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
            HStack(spacing: 5) {
                if let systemImage { Image(systemName: systemImage) }
                Text(title)
            }
        }
        .buttonStyle(ChipButtonStyle(color: color, isOn: isOn, minWidth: minWidth))
        .accessibilityAddTraits(isOn ? [.isToggle, .isSelected] : .isToggle)
    }
}

/// A setting on its own row: the sentence on the left, a solid "On" block (or a gray "Off") on the right.
struct SwitchRow: View {
    let title: String
    @Binding var isOn: Bool
    var color: Color = Theme.accent

    var body: some View {
        Button { isOn.toggle() } label: {
            HStack(spacing: 10) {
                Text(title)
                    .font(Theme.label)
                    .foregroundStyle(Theme.text)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Text(isOn ? "On" : "Off")
                    .font(Theme.ui(12, isOn ? .semibold : .medium))
                    .foregroundStyle(isOn ? Theme.onAccent : Theme.textBody)
                    .frame(width: 42, height: 24)
                    .background(RoundedRectangle(cornerRadius: Theme.smallCorner, style: .continuous).fill(isOn ? color : Theme.control))
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(.isToggle)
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
                .font(Theme.label)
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
            .font(Theme.label)
            .padding(.horizontal, 8)
            .frame(height: 26)
            .background(RoundedRectangle(cornerRadius: Theme.smallCorner, style: .continuous).fill(Theme.well))
            .overlay(RoundedRectangle(cornerRadius: Theme.smallCorner, style: .continuous).strokeBorder(Theme.strokeStrong))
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
            HStack(spacing: 6) {
                if let systemImage { Image(systemName: systemImage).foregroundStyle(Theme.textBody) }
                Text(title).lineLimit(1)
                Spacer(minLength: 2)
                Image(systemName: "chevron.up.chevron.down").font(Theme.ui(9, .semibold)).foregroundStyle(Theme.textDim)
            }
            .font(Theme.label)
            .foregroundStyle(Theme.text)
            .padding(.horizontal, 9)
            .frame(width: width, height: 26)
            .frame(maxWidth: flexible ? .infinity : nil)
            .background(RoundedRectangle(cornerRadius: Theme.smallCorner, style: .continuous).fill(Theme.control))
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
        HStack(spacing: 5) {
            Text(title)
            Text(key)
                .font(Theme.ui(10, .semibold))
                .padding(.horizontal, 4)
                .frame(minWidth: 16, minHeight: 15)
                .background(RoundedRectangle(cornerRadius: Theme.innerCorner, style: .continuous).fill(ForegroundStyle().opacity(0.16)))
        }
    }
}
