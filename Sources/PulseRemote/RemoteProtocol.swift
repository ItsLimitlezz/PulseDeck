import Foundation
import PulseCore

// MARK: - What a phone may change

/// The effects a phone can set. This list is the allowlist: nothing else in the show, and nothing in
/// `SafetySettings`, can be named by a phone.
public enum RemoteFX: String, CaseIterable, Sendable {
    case brightness
    case zoomPulse, pump, trails, glitch, rgbSplit, shake, ripple, radialBlur, swirl, fisheye, strobe, invert
    case kaleido, mirror, tile
    case edgeGlow, bloom, pixelate, posterize, halftone, pixelSort, vhs, filmGrain
    case hueShift, hueSpin, desaturate, contrast, duotone, duotoneHue1, duotoneHue2, vignette

    var label: String {
        switch self {
        case .brightness: "Brightness"
        case .zoomPulse: "Zoom pulse"
        case .pump: "Pump"
        case .trails: "Trails"
        case .glitch: "Glitch"
        case .rgbSplit: "RGB split"
        case .shake: "Shake"
        case .ripple: "Ripple"
        case .radialBlur: "Radial blur"
        case .swirl: "Swirl"
        case .fisheye: "Fisheye"
        case .strobe: "Strobe per beat"
        case .invert: "Invert every"
        case .kaleido: "Kaleido"
        case .mirror: "Mirror"
        case .tile: "Tile"
        case .edgeGlow: "Edge glow"
        case .bloom: "Bloom"
        case .pixelate: "Pixelate"
        case .posterize: "Posterize"
        case .halftone: "Halftone"
        case .pixelSort: "Pixel sort"
        case .vhs: "VHS"
        case .filmGrain: "Film grain"
        case .hueShift: "Hue shift"
        case .hueSpin: "Hue spin"
        case .desaturate: "Desaturate"
        case .contrast: "Contrast"
        case .duotone: "Duotone"
        case .duotoneHue1: "Duotone shadows"
        case .duotoneHue2: "Duotone highlights"
        case .vignette: "Vignette"
        }
    }

    var group: String {
        switch self {
        case .brightness: "Master"
        case .zoomPulse, .pump, .trails, .glitch, .rgbSplit, .shake, .ripple, .radialBlur, .swirl, .fisheye, .strobe, .invert: "Motion"
        case .kaleido, .mirror, .tile: "Geometry"
        case .edgeGlow, .bloom, .pixelate, .posterize, .halftone, .pixelSort, .vhs, .filmGrain: "Stylize"
        case .hueShift, .hueSpin, .desaturate, .contrast, .duotone, .duotoneHue1, .duotoneHue2, .vignette: "Colour"
        }
    }

    /// Names of the choices; the value is then an index into them. Nil for a slider.
    var options: [String]? {
        switch self {
        case .strobe: StrobeFXRate.allCases.map(\.displayName)
        case .invert, .kaleido, .tile: steps.map { $0 == 0 ? "Off" : "\($0)" }
        case .mirror: ["Off", "Horiz", "Vert", "Quad"]
        default: nil
        }
    }

    private var steps: [Int] {
        switch self {
        case .invert: [0, 1, 2, 4, 8]
        case .kaleido: [0, 2, 3, 4, 6, 8, 12, 16]
        case .tile: [0, 2, 3, 4]
        default: []
        }
    }

    var range: ClosedRange<Double> {
        if let options { return 0...Double(options.count - 1) }
        return switch self {
        case .brightness: 0...2
        case .trails: 0...0.97
        case .fisheye: -1...1
        default: 0...1
        }
    }

    private var keyPath: WritableKeyPath<FXSettings, Float>? {
        switch self {
        case .brightness: \.brightness
        case .zoomPulse: \.zoomPulse
        case .pump: \.pump
        case .trails: \.trails
        case .glitch: \.glitch
        case .rgbSplit: \.rgbSplit
        case .shake: \.shake
        case .ripple: \.ripple
        case .radialBlur: \.radialBlur
        case .swirl: \.swirl
        case .fisheye: \.fisheye
        case .edgeGlow: \.edgeGlow
        case .bloom: \.bloom
        case .pixelate: \.pixelate
        case .posterize: \.posterize
        case .halftone: \.halftone
        case .pixelSort: \.pixelSort
        case .vhs: \.vhs
        case .filmGrain: \.filmGrain
        case .hueShift: \.hueShift
        case .hueSpin: \.hueSpinPerBar
        case .desaturate: \.desaturate
        case .contrast: \.contrast
        case .duotone: \.duotone
        case .duotoneHue1: \.duotoneHue1
        case .duotoneHue2: \.duotoneHue2
        case .vignette: \.vignette
        case .strobe, .invert, .kaleido, .mirror, .tile: nil
        }
    }

    public func value(in fx: FXSettings) -> Double {
        if let keyPath { return (Double(fx[keyPath: keyPath]) * 1000).rounded() / 1000 }
        let index: Int? = switch self {
        case .strobe: StrobeFXRate.allCases.firstIndex(of: fx.strobe)
        case .mirror: MirrorMode.allCases.firstIndex(of: fx.mirror)
        case .invert: steps.firstIndex(of: fx.invertEveryBeats)
        case .kaleido: steps.firstIndex(of: fx.kaleidoSegments)
        case .tile: steps.firstIndex(of: fx.tile)
        default: nil
        }
        return Double(index ?? 0)
    }

    /// True for a finite number in range (and a whole one for a choice).
    public func accepts(_ v: Double) -> Bool {
        v.isFinite && range.contains(v) && (options == nil || v == v.rounded())
    }

    /// `v` must have passed `accepts`.
    public func set(_ v: Double, in fx: inout FXSettings) {
        guard accepts(v) else { return }
        if let keyPath {
            fx[keyPath: keyPath] = Float(v)
            return
        }
        let i = Int(v)
        switch self {
        case .strobe: fx.strobe = StrobeFXRate.allCases[i]
        case .mirror: fx.mirror = MirrorMode.allCases[i]
        case .invert: fx.invertEveryBeats = steps[i]
        case .kaleido: fx.kaleidoSegments = steps[i]
        case .tile: fx.tile = steps[i]
        default: break
        }
    }
}

/// Everything a phone can ask for. `layout` is the generation of the grid the phone was looking at, so a tap can
/// never land on a different clip because banks or layers were added or removed in the meantime.
public enum RemoteCommand: Equatable, Sendable {
    case column(Int, layout: Int)
    case cell(layer: Int, column: Int, layout: Int)
    case clear(layer: Int, layout: Int)
    case bank(Int, layout: Int)
    case look(String)
    case preset(String)
    case fx(RemoteFX, Double)
    case autoVJ(Bool)
    case blackout(Bool)
    case flash
    case tap

    private struct Raw: Decodable {
        var k: String
        var g: Int?, l: Int?, c: Int?, b: Int?
        var on: Bool?
        var n: String?
        var v: Double?
    }

    /// Nil for anything that is not a known command with every value in range.
    static func decode(_ body: Data) -> RemoteCommand? {
        guard let r = try? JSONDecoder().decode(Raw.self, from: body) else { return nil }
        let column = r.c.flatMap { (0..<Show.maxBankCount * Show.columnCount).contains($0) ? $0 : nil }
        let layer = r.l.flatMap { (0..<Show.maxLayerCount).contains($0) ? $0 : nil }
        switch r.k {
        case "column":
            guard let g = r.g, let column else { return nil }
            return .column(column, layout: g)
        case "cell":
            guard let g = r.g, let layer, let column else { return nil }
            return .cell(layer: layer, column: column, layout: g)
        case "clear":
            guard let g = r.g, let layer else { return nil }
            return .clear(layer: layer, layout: g)
        case "bank":
            guard let g = r.g, let b = r.b, (0..<Show.maxBankCount).contains(b) else { return nil }
            return .bank(b, layout: g)
        case "look":
            guard let n = r.n, GenreLook.named(n) != nil else { return nil }
            return .look(n)
        case "preset":
            guard let n = r.n, FXPreset.all.contains(where: { $0.name == n }) else { return nil }
            return .preset(n)
        case "fx":
            guard let n = r.n, let field = RemoteFX(rawValue: n), let v = r.v, field.accepts(v) else { return nil }
            return .fx(field, v)
        case "auto": return r.on.map { .autoVJ($0) }
        case "blackout": return r.on.map { .blackout($0) }
        case "flash": return .flash
        case "tap": return .tap
        default: return nil
        }
    }
}

/// A message from the phone.
struct ClientMessage: Decodable {
    /// "pair", "auth" or "c" (a command).
    var t: String
    var cn: String?      // client nonce
    var id: String?
    var name: String?
    var proof: String?
    var s: Int?          // command counter
    var b: String?       // command body, JSON
    var m: String?       // command MAC
}

// MARK: - What a phone sees

/// The grid as the phone draws it: names and colours only, never file paths.
public struct RemoteLayout: Encodable, Equatable, Sendable {
    public struct Cell: Encodable, Equatable, Sendable {
        public var n: String
        /// Hue and saturation, 0...1.
        public var h: Double
        public var s: Double
        public init(name: String, hue: Double, saturation: Double) {
            n = String(name.prefix(60)); h = hue; s = saturation
        }
    }

    public var g: Int
    public var bank: Int
    public var banks: [String]
    /// Index 0 is the bottom layer, as in `Show.layers`.
    public var layers: [String]
    /// `[layer][slot]` for the bank on screen.
    public var cells: [[Cell?]]
    /// Look name per column of the bank on screen.
    public var looks: [String?]

    public init(generation: Int, bank: Int, banks: [String], layers: [String], cells: [[Cell?]], looks: [String?]) {
        g = generation
        self.bank = bank
        self.banks = banks.map { String($0.prefix(40)) }
        self.layers = layers.map { String($0.prefix(40)) }
        self.cells = cells
        self.looks = looks
    }
}

/// The part that changes while a show runs.
public struct RemoteLive: Encodable, Equatable, Sendable {
    /// Column playing on each layer, counted across all banks.
    public var play: [Int?]
    public var fx: [String: Double]
    public var preset: String?
    public var bpm: Double
    public var tempo: Bool
    public var black: Bool
    public var auto: Bool
    /// Bars until the next Auto VJ change.
    public var next: Int?
    /// Flashes per second the limiter allows; nil when it is off. For display only.
    public var limit: Double?

    public init(play: [Int?], fx: FXSettings, preset: String?, bpm: Double, hasTempo: Bool, autoVJ: Bool, next: Int?, safety: SafetySettings) {
        self.play = play
        self.fx = Dictionary(uniqueKeysWithValues: RemoteFX.allCases.map { ($0.rawValue, $0.value(in: fx)) })
        self.preset = preset
        self.bpm = (bpm * 10).rounded() / 10
        self.tempo = hasTempo
        self.black = fx.blackout
        self.auto = autoVJ
        self.next = next
        self.limit = safety.strobeLimiterEnabled ? (Double(safety.maxFlashesPerSecond) * 10).rounded() / 10 : nil
    }
}

/// Effects, presets and looks the page builds its controls from. Sent once per connection.
struct RemoteCatalog: Encodable {
    struct Field: Encodable { var id: String, label: String, group: String, min: Double, max: Double, def: Double, opts: [String]? }
    struct Preset: Encodable { var n: String, i: Double }
    struct Look: Encodable { var n: String, tag: String, h: Double, s: Double }

    var fields: [Field]
    var presets: [Preset]
    var looks: [Look]

    init() {
        let defaults = FXSettings()
        fields = RemoteFX.allCases.map {
            Field(id: $0.rawValue, label: $0.label, group: $0.group, min: $0.range.lowerBound, max: $0.range.upperBound,
                  def: $0.value(in: defaults), opts: $0.options)
        }
        presets = FXPreset.all.map { Preset(n: $0.name, i: Double($0.intensity)) }
        looks = GenreLook.all.map {
            Look(n: $0.name, tag: $0.tagline, h: Double($0.swatch.0), s: Double($0.layers.first?.clip.params.saturation ?? 1))
        }
    }
}

/// Messages to the phone: a type and at most one payload.
enum ServerMessage {
    private struct Hello: Encodable { var t = "hello"; var n: String }
    private struct Paired: Encodable { var t = "paired"; var id: String }
    private struct Text: Encodable { var t: String; var m: String? }
    private struct Payload<D: Encodable>: Encodable { var t: String; var d: D; var beat: Double? }

    static func hello(nonce: String) -> Data { json(Hello(n: nonce)) }
    static func paired(_ id: UUID) -> Data { json(Paired(id: id.uuidString)) }
    static func signedIn() -> Data { json(Text(t: "ok", m: nil)) }
    static func denied(_ why: String) -> Data { json(Text(t: "denied", m: why)) }
    static func note(_ text: String) -> Data { json(Text(t: "note", m: text)) }
    static func catalog(_ c: RemoteCatalog) -> Data { json(Payload(t: "catalog", d: c, beat: nil)) }
    static func layout(_ l: RemoteLayout) -> Data { json(Payload(t: "layout", d: l, beat: nil)) }
    /// `beat` is the position in the bar, 0..<4, at the moment of sending.
    static func live(_ l: RemoteLive, beat: Double) -> Data { json(Payload(t: "live", d: l, beat: (beat * 1000).rounded() / 1000)) }

    private static func json(_ v: some Encodable) -> Data { (try? JSONEncoder().encode(v)) ?? Data("{}".utf8) }
}
