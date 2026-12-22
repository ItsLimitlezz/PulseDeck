import Foundation

// MARK: - Genre looks
//
// A Genre Look is a ready-made visual style: two or three layered generators
// with a palette, layer blend/opacity/audio-modulation, and a master-FX scene.
// Applying a look to a column fills that column's cells (bottom → top layer),
// sets those layers' blend/opacity/modulation, and stores the FX scene in
// `Show.columnFX[column]` so triggering the column switches the whole vibe.

public struct LookLayer: Sendable, Equatable {
    public var clip: Clip
    public var blend: BlendMode
    public var opacity: Float
    public var modSource: ModSource
    public var modAmount: Float

    public init(_ kind: GeneratorKind, hue1: Float, hue2: Float, speed: Float = 1, intensity: Float = 1,
                saturation: Float = 1, blend: BlendMode = .normal, opacity: Float = 1,
                mod: ModSource = .none, modAmount: Float = 1, configure: ((inout GeneratorParams) -> Void)? = nil) {
        var c = Clip.generator(kind)
        c.params.hue1 = hue1
        c.params.hue2 = hue2
        c.params.speed = speed
        c.params.intensity = intensity
        c.params.saturation = saturation
        configure?(&c.params)
        self.clip = c
        self.blend = blend
        self.opacity = opacity
        self.modSource = mod
        self.modAmount = modAmount
    }
}

public struct GenreLook: Sendable, Identifiable, Equatable {
    public var id: String { name }
    public var name: String
    public var tagline: String
    /// Typical tempo range of the genre (used to suggest the BPM search range).
    public var bpmMin: Double
    public var bpmMax: Double
    /// Index 0 = bottom layer. At most `Show.layerCount` entries.
    public var layers: [LookLayer]
    public var fx: FXSettings
    /// Two representative hues for UI swatches.
    public var swatch: (Float, Float) { (layers.first?.clip.params.hue1 ?? 0, layers.first?.clip.params.hue2 ?? 0) }

    public static func == (a: GenreLook, b: GenreLook) -> Bool { a.name == b.name }

    public static let all: [GenreLook] = [
        GenreLook(
            name: "Tech House", tagline: "Dark, minimal, smoky — deep red & teal, heavy vignette",
            bpmMin: 120, bpmMax: 130,
            layers: [
                LookLayer(.smoke, hue1: 0.98, hue2: 0.50, speed: 0.6, intensity: 1.0, saturation: 0.85),
                LookLayer(.lightSweep, hue1: 0.50, hue2: 0.98, speed: 0.5, intensity: 0.55, saturation: 0.8,
                          blend: .add, opacity: 0.55) { $0.white = false; $0.fixtures = 4 },
                LookLayer(.minimalPulse, hue1: 0.0, hue2: 0.52, speed: 1, intensity: 1.0, saturation: 0.7,
                          blend: .add, opacity: 1.0),
            ],
            fx: { var f = FXSettings(); f.vignette = 0.55; f.pump = 0.3; f.brightness = 1.0; f.zoomPulse = 0.12; f.filmGrain = 0.25; f.bloom = 0.3; return f }()),
        GenreLook(
            name: "Techno", tagline: "Stark black & white: LED dot shapes, jittery wireframes, grain",
            bpmMin: 125, bpmMax: 150,
            layers: [
                LookLayer(.dotMatrix, hue1: 0, hue2: 0, speed: 1, intensity: 0.95, saturation: 0),
                LookLayer(.wireframe, hue1: 0, hue2: 0, speed: 1, intensity: 0.9, saturation: 0,
                          blend: .screen, opacity: 0.85),
                LookLayer(.oscilloscope, hue1: 0, hue2: 0, speed: 1.2, intensity: 0.6, saturation: 0,
                          blend: .screen, opacity: 0.4),
            ],
            fx: { var f = FXSettings(); f.desaturate = 1; f.contrast = 0.35; f.filmGrain = 0.4; f.vignette = 0.45
                  f.glitch = 0.15; f.invertEveryBeats = 8; f.pump = 0.2; return f }()),
        GenreLook(
            name: "Industrial", tagline: "Slashed white bars, scribbled spheres and melting streaks",
            bpmMin: 130, bpmMax: 150,
            layers: [
                LookLayer(.slashBars, hue1: 0, hue2: 0, speed: 1, intensity: 1, saturation: 0),
                LookLayer(.scribbleSphere, hue1: 0, hue2: 0, speed: 0.8, intensity: 0.9, saturation: 0,
                          blend: .difference, opacity: 0.9),
            ],
            fx: { var f = FXSettings(); f.desaturate = 1; f.contrast = 0.6; f.pixelSort = 0.35; f.filmGrain = 0.5
                  f.vignette = 0.5; f.shake = 0.25; return f }()),
        GenreLook(
            name: "House", tagline: "Warm, groovy plasma with rings on the beat",
            bpmMin: 118, bpmMax: 128,
            layers: [
                LookLayer(.plasma, hue1: 0.05, hue2: 0.90, speed: 0.8, intensity: 0.9),
                LookLayer(.beatRings, hue1: 0.10, hue2: 0.95, speed: 1, intensity: 0.8, blend: .add, opacity: 0.75),
            ],
            fx: { var f = FXSettings(); f.zoomPulse = 0.3; f.hueSpinPerBar = 0.02; f.vignette = 0.3; f.bloom = 0.35; return f }()),
        GenreLook(
            name: "Deep House", tagline: "Moody purple prisms through haze, soft trails",
            bpmMin: 115, bpmMax: 125,
            layers: [
                LookLayer(.smoke, hue1: 0.72, hue2: 0.62, speed: 0.5, intensity: 0.6, saturation: 0.8),
                LookLayer(.prism, hue1: 0.75, hue2: 0.55, speed: 0.6, intensity: 0.8, blend: .screen, opacity: 0.85),
            ],
            fx: { var f = FXSettings(); f.trails = 0.6; f.vignette = 0.5; f.brightness = 0.9; f.bloom = 0.5; return f }()),
        GenreLook(
            name: "Dubstep", tagline: "Toxic green & purple wobble, glitch and RGB tears",
            bpmMin: 135, bpmMax: 150,
            layers: [
                LookLayer(.wobble, hue1: 0.33, hue2: 0.80, speed: 1, intensity: 1, mod: .bass, modAmount: 0.4),
                LookLayer(.glitchBlocks, hue1: 0.80, hue2: 0.33, speed: 1.2, intensity: 0.9, blend: .screen,
                          opacity: 0.8, mod: .kick, modAmount: 0.7),
            ],
            fx: { var f = FXSettings(); f.rgbSplit = 0.6; f.glitch = 0.5; f.zoomPulse = 0.45; f.vignette = 0.4; f.shake = 0.5; f.vhs = 0.25; return f }()),
        GenreLook(
            name: "Drum & Bass", tagline: "Fast cyan/orange hex ripples through hyperspace",
            bpmMin: 160, bpmMax: 180,
            layers: [
                LookLayer(.warpStars, hue1: 0.52, hue2: 0.08, speed: 1.6, intensity: 0.9),
                LookLayer(.hexGrid, hue1: 0.08, hue2: 0.52, speed: 1.5, intensity: 0.9, blend: .add, opacity: 0.8),
            ],
            fx: { var f = FXSettings(); f.zoomPulse = 0.4; f.rgbSplit = 0.3; f.pump = 0.3; f.radialBlur = 0.35; return f }()),
        GenreLook(
            name: "Trance", tagline: "Euphoric kaleidoscopic tunnels in cyan and magenta",
            bpmMin: 132, bpmMax: 142,
            layers: [
                LookLayer(.tunnel, hue1: 0.55, hue2: 0.85, speed: 1, intensity: 0.9),
                LookLayer(.fractal, hue1: 0.85, hue2: 0.55, speed: 0.8, intensity: 0.8, blend: .screen, opacity: 0.7),
            ],
            fx: { var f = FXSettings(); f.kaleidoSegments = 6; f.hueSpinPerBar = 0.05; f.zoomPulse = 0.25; f.trails = 0.3; f.bloom = 0.45; return f }()),
        GenreLook(
            name: "Synthwave", tagline: "Retro sunset grid with neon oscilloscope",
            bpmMin: 90, bpmMax: 120,
            layers: [
                LookLayer(.synthGrid, hue1: 0.88, hue2: 0.08, speed: 1, intensity: 1),
                LookLayer(.oscilloscope, hue1: 0.50, hue2: 0.88, speed: 1, intensity: 0.8, blend: .add, opacity: 0.6),
            ],
            fx: { var f = FXSettings(); f.vignette = 0.35; f.rgbSplit = 0.15; f.zoomPulse = 0.15; f.vhs = 0.45; f.bloom = 0.35; return f }()),
        GenreLook(
            name: "Hardstyle", tagline: "Red & white lasers with kick explosions",
            bpmMin: 140, bpmMax: 185,      // hardstyle ~150, rawstyle / euphoric up to ~180
            layers: [
                LookLayer(.lasers, hue1: 0.0, hue2: 0.0, speed: 1.3, intensity: 1, saturation: 0.9),
                LookLayer(.particles, hue1: 0.02, hue2: 0.0, speed: 1.2, intensity: 1, saturation: 0.6,
                          blend: .add, opacity: 0.9, mod: .kick, modAmount: 0.5),
            ],
            fx: { var f = FXSettings(); f.zoomPulse = 0.6; f.strobe = .one; f.pump = 0.4; f.rgbSplit = 0.3; f.shake = 0.45; f.radialBlur = 0.3; return f }()),
        GenreLook(
            name: "Warehouse", tagline: "Box tunnel slamming through barcode rows and flipping crosses",
            bpmMin: 128, bpmMax: 145,
            layers: [
                LookLayer(.barcode, hue1: 0, hue2: 0, speed: 1, intensity: 0.55, saturation: 0, opacity: 0.6),
                LookLayer(.boxTunnel, hue1: 0, hue2: 0, speed: 1, intensity: 1, saturation: 0,
                          blend: .difference, opacity: 1),
                LookLayer(.crossGrid, hue1: 0, hue2: 0, speed: 1, intensity: 0.8, saturation: 0,
                          blend: .screen, opacity: 0.55, mod: .beatPulse, modAmount: 0.4),
            ],
            fx: { var f = FXSettings(); f.desaturate = 1; f.contrast = 0.5; f.filmGrain = 0.35; f.vignette = 0.4
                  f.zoomPulse = 0.25; f.shake = 0.15; f.invertEveryBeats = 16; return f }()),
        GenreLook(
            name: "Hypnotic", tagline: "Moiré interference over bending op-art stripes",
            bpmMin: 125, bpmMax: 140,
            layers: [
                LookLayer(.moire, hue1: 0, hue2: 0, speed: 0.6, intensity: 0.95, saturation: 0),
                LookLayer(.opWaves, hue1: 0, hue2: 0, speed: 0.8, intensity: 1, saturation: 0,
                          blend: .multiply, opacity: 0.55, mod: .altBarGate, modAmount: 1),
            ],
            fx: { var f = FXSettings(); f.desaturate = 1; f.contrast = 0.3; f.filmGrain = 0.3; f.vignette = 0.5
                  f.trails = 0.25; f.pump = 0.15; return f }()),
        GenreLook(
            name: "Chill", tagline: "Slow pastel cells and plasma, long trails",
            bpmMin: 70, bpmMax: 110,
            layers: [
                LookLayer(.plasma, hue1: 0.55, hue2: 0.95, speed: 0.35, intensity: 0.7, saturation: 0.55),
                LookLayer(.voronoi, hue1: 0.45, hue2: 0.90, speed: 0.4, intensity: 0.7, saturation: 0.6,
                          blend: .screen, opacity: 0.6),
            ],
            fx: { var f = FXSettings(); f.trails = 0.8; f.vignette = 0.3; f.brightness = 0.9; f.bloom = 0.4; f.ripple = 0.2; return f }()),
    ]

    public static func named(_ name: String) -> GenreLook? { all.first { $0.name == name } }
}

public extension Show {
    /// Applies a Genre Look to `column`: fills that column's cells bottom-up,
    /// clears the remaining layers' cells in that column, sets the used layers'
    /// blend/opacity/modulation, and stores the FX scene for the column.
    mutating func applyLook(_ look: GenreLook, toColumn column: Int) {
        guard (0..<totalColumns).contains(column) else { return }
        for i in layers.indices {
            if i < look.layers.count {
                let l = look.layers[i]
                var clip = l.clip
                clip.id = UUID()
                clip.name = "\(look.name) · \(clip.name)"
                layers[i].cells[column] = clip
                layers[i].blend = l.blend
                layers[i].opacity = l.opacity
                layers[i].modSource = l.modSource
                layers[i].modAmount = l.modAmount
            } else {
                layers[i].cells[column] = nil
            }
        }
        columnFX[column] = look.fx
        columnLooks[column] = look.name
    }

    /// Fills a bank's eight columns with the first eight Genre Looks (ready to play).
    mutating func applyGenreBank(toBank bank: Int = 0) {
        for (c, look) in zip(columns(inBank: bank), GenreLook.all) {
            applyLook(look, toColumn: c)
        }
    }

    /// The master FX to switch to when `column` is triggered (keeps brightness/blackout).
    func fxForTriggeredColumn(_ column: Int) -> FXSettings? {
        guard columnFX.indices.contains(column), var f = columnFX[column] else { return nil }
        f.brightness = fx.brightness
        f.blackout = fx.blackout
        return f
    }
}

// MARK: - Energy tags (used by Auto VJ "Follow the energy")

public extension GenreLook {
    /// 0 = calm … 1 = intense.
    var intensity: Float {
        switch name {
        case "Chill": 0.1
        case "Deep House": 0.3
        case "Synthwave": 0.4
        case "Tech House": 0.45
        case "House": 0.5
        case "Trance": 0.65
        case "Techno": 0.75
        case "Industrial": 0.85
        case "Warehouse": 0.8
        case "Hypnotic": 0.6
        case "Drum & Bass": 0.85
        case "Dubstep": 0.95
        case "Hardstyle": 1.0
        default: 0.5
        }
    }
}

public extension FXPreset {
    /// 0 = calm … 1 = intense (rough, from how much beat-driven FX the preset uses).
    var intensity: Float {
        let f = fx
        var v: Float = 0
        v += f.zoomPulse * 0.5 + f.rgbSplit * 0.5 + f.glitch * 0.7 + f.pump * 0.4
        v += f.strobe == .off ? 0 : 0.6
        v += f.invertEveryBeats > 0 ? 0.4 : 0
        return min(1, v)
    }
}
