import Foundation
import CoreGraphics

// MARK: - Enums

public enum BlendMode: String, Codable, CaseIterable, Sendable, Identifiable {
    case normal, add, screen, multiply, difference, lighten
    public var id: String { rawValue }
    public var displayName: String { rawValue.capitalized }
    /// Stable integer passed to shaders.
    public var shaderIndex: Int32 { Int32(BlendMode.allCases.firstIndex(of: self)!) }
}

/// Audio modulation source for a layer's opacity.
public enum ModSource: String, Codable, CaseIterable, Sendable, Identifiable {
    case none, bass, mid, high, kick
    /// 1 on each beat, decaying over the beat.
    case beatPulse
    /// Layer visible on every other beat (even beats on, odd beats off).
    case altBeatGate
    /// Layer visible on every other bar.
    case altBarGate
    public var id: String { rawValue }
    public var displayName: String {
        switch self {
        case .none: "None"
        case .bass: "Bass"
        case .mid: "Mid"
        case .high: "High"
        case .kick: "Kick"
        case .beatPulse: "Beat pulse"
        case .altBeatGate: "Alt-beat gate"
        case .altBarGate: "Alt-bar gate"
        }
    }
}

public enum AdvanceMode: String, Codable, CaseIterable, Sendable, Identifiable {
    case next, random
    public var id: String { rawValue }
}

public enum FitMode: String, Codable, CaseIterable, Sendable, Identifiable {
    case cover, contain, stretch
    public var id: String { rawValue }
    public var shaderIndex: Int32 { Int32(FitMode.allCases.firstIndex(of: self)!) }
}

public enum MirrorMode: String, Codable, CaseIterable, Sendable, Identifiable {
    case off, horizontal, vertical, quad
    public var id: String { rawValue }
    public var shaderIndex: Int32 { Int32(MirrorMode.allCases.firstIndex(of: self)!) }
}

/// Master strobe FX rate in flashes per beat.
public enum StrobeFXRate: String, Codable, CaseIterable, Sendable, Identifiable {
    case off, half, one, two, four
    public var id: String { rawValue }
    public var flashesPerBeat: Double {
        switch self {
        case .off: 0
        case .half: 0.5
        case .one: 1
        case .two: 2
        case .four: 4
        }
    }
    public var displayName: String {
        switch self {
        case .off: "Off"
        case .half: "1/2"
        case .one: "1"
        case .two: "2"
        case .four: "4"
        }
    }
}

/// Output rotation for sideways-mounted panels. Content is composed at the
/// screen's `width × height`, then rotated when presented to the display.
public enum OutputRotation: Int, Codable, CaseIterable, Sendable, Identifiable {
    case r0 = 0, r90 = 90, r180 = 180, r270 = 270
    public var id: Int { rawValue }
    public var swapsAxes: Bool { self == .r90 || self == .r270 }
}

public enum GeneratorKind: String, Codable, CaseIterable, Sendable, Identifiable {
    // Visual generators
    case tunnel, lasers, plasma, strobeGrid, beatRings, warpStars, spectrum, scanlines, colorFlash
    // Light-mode generators (the screen acts as a lighting fixture)
    case lightWash, lightStrobe, lightChase, lightSweep, lightBlinder
    // Genre-flavoured generators (appended; shader indices must stay stable)
    case smoke, minimalPulse, wobble, glitchBlocks, hexGrid, voronoi, oscilloscope, synthGrid, particles, fractal, prism
    // More generators (appended)
    case aurora, metaballs, lightning, terrain, digitalRain, sunburst, liquidMetal, ink
    // Techno / monochrome toolkit (appended)
    case dotMatrix, wireframe, slashBars, scribbleSphere
    // Techno toolkit, batch 2 (appended)
    case boxTunnel, moire, barcode, opWaves, crossGrid

    public var id: String { rawValue }

    public var isLight: Bool {
        switch self {
        case .lightWash, .lightStrobe, .lightChase, .lightSweep, .lightBlinder: true
        default: false
        }
    }

    /// Stable integer passed to shaders.
    public var shaderIndex: Int32 { Int32(GeneratorKind.allCases.firstIndex(of: self)!) }

    public var displayName: String {
        switch self {
        case .tunnel: "Tunnel"
        case .lasers: "Lasers"
        case .plasma: "Plasma"
        case .strobeGrid: "Strobe Grid"
        case .beatRings: "Beat Rings"
        case .warpStars: "Warp Stars"
        case .spectrum: "Spectrum"
        case .scanlines: "Scanlines"
        case .colorFlash: "Color Flash"
        case .lightWash: "Wash"
        case .lightStrobe: "Strobe"
        case .lightChase: "Chase"
        case .lightSweep: "Bar Sweep"
        case .lightBlinder: "Blinder"
        case .smoke: "Smoke"
        case .minimalPulse: "Minimal Pulse"
        case .wobble: "Wobble"
        case .glitchBlocks: "Glitch Blocks"
        case .hexGrid: "Hex Grid"
        case .voronoi: "Cells"
        case .oscilloscope: "Oscilloscope"
        case .synthGrid: "Synth Grid"
        case .particles: "Particles"
        case .fractal: "Fractal"
        case .prism: "Prism"
        case .aurora: "Aurora"
        case .metaballs: "Metaballs"
        case .lightning: "Lightning"
        case .terrain: "Terrain"
        case .digitalRain: "Digital Rain"
        case .sunburst: "Sunburst"
        case .liquidMetal: "Liquid Metal"
        case .ink: "Ink"
        case .dotMatrix: "Dot Matrix"
        case .wireframe: "Wireframe"
        case .slashBars: "Slash Bars"
        case .scribbleSphere: "Scribble Sphere"
        case .boxTunnel: "Box Tunnel"
        case .moire: "Moiré"
        case .barcode: "Barcode"
        case .opWaves: "Op Waves"
        case .crossGrid: "Cross Grid"
        }
    }

    /// One-line description (UI tooltips).
    public var blurb: String {
        switch self {
        case .tunnel: "Infinite tunnel that punches on the kick"
        case .lasers: "Fanning laser beams"
        case .plasma: "Liquid colour plasma"
        case .strobeGrid: "Grid of cells flashing on the beat"
        case .beatRings: "Rings bursting outward on every beat"
        case .warpStars: "Hyperspace star field"
        case .spectrum: "Spectrum analyser bars"
        case .scanlines: "CRT scanlines and sweeps"
        case .colorFlash: "Full-frame colour hits"
        case .lightWash: "Full-screen colour wash"
        case .lightStrobe: "Beat strobe (1/4–1/16)"
        case .lightChase: "Fixtures chasing on the beat"
        case .lightSweep: "Moving-head beams sweeping"
        case .lightBlinder: "Blinder hit on the downbeat"
        case .smoke: "Dark haze lit by kick flashes — tech house"
        case .minimalPulse: "A single thin line that pulses — minimal / dark"
        case .wobble: "Bass-wobble liquid bars — dubstep"
        case .glitchBlocks: "Datamosh blocks and tears on the hits — dubstep / riddim"
        case .hexGrid: "Hexagons rippling out on beats — DnB"
        case .voronoi: "Organic glowing cells — deep / chill"
        case .oscilloscope: "Neon waveform traces — synthwave / techno"
        case .synthGrid: "Retro horizon grid and sun — synthwave"
        case .particles: "Particles exploding on the kick — hardstyle / EDM"
        case .fractal: "Kaleidoscopic folding fractal — trance / psy"
        case .prism: "Refracting light beams — deep house / melodic"
        case .aurora: "Flowing northern-lights ribbons — melodic / chill"
        case .metaballs: "Gooey blobs merging on the bass — house / funky"
        case .lightning: "Electric arcs striking on the kick — bass music"
        case .terrain: "Wireframe mountains flying under you — techno / retro"
        case .digitalRain: "Falling glyph streams — techno / cyber"
        case .sunburst: "Rotating rays bursting on the beat — festival / EDM"
        case .liquidMetal: "Chrome liquid reflecting the beat — tech / bass"
        case .ink: "Ink blooming in water — deep / ambient"
        case .dotMatrix: "Shapes built from flickering LED dots — techno"
        case .wireframe: "Jittery rotating wireframe solids — techno / industrial"
        case .slashBars: "Bold bars cut by diagonal slashes — techno / industrial"
        case .scribbleSphere: "Tangled line sphere in floating dust — dark techno"
        case .boxTunnel: "Squares rushing out, one per beat, turning each bar — warehouse techno"
        case .moire: "Interfering ring patterns that shift on the kick — hypnotic techno"
        case .barcode: "Barcode rows stepping on 16ths, inverting on the hit — techno / industrial"
        case .opWaves: "Op-art stripes bent by travelling bulges — hypnotic / minimal"
        case .crossGrid: "Grid of plus signs flipping to × on every beat — techno"
        }
    }

    public static var visuals: [GeneratorKind] { allCases.filter { !$0.isLight } }
    public static var lights: [GeneratorKind] { allCases.filter { $0.isLight } }
}

public enum ChasePattern: String, Codable, CaseIterable, Sendable, Identifiable {
    case leftToRight, pingPong, random, centerOut
    public var id: String { rawValue }
    public var shaderIndex: Int32 { Int32(ChasePattern.allCases.firstIndex(of: self)!) }
    public var displayName: String {
        switch self {
        case .leftToRight: "L → R"
        case .pingPong: "Ping-pong"
        case .random: "Random"
        case .centerOut: "Center-out"
        }
    }
}

/// Light strobe rate as a note value: 1/4 = once per beat, 1/8 = 2 per beat, 1/16 = 4 per beat.
public enum LightStrobeRate: String, Codable, CaseIterable, Sendable, Identifiable {
    case quarter, eighth, sixteenth
    public var id: String { rawValue }
    public var flashesPerBeat: Double {
        switch self {
        case .quarter: 1
        case .eighth: 2
        case .sixteenth: 4
        }
    }
    public var displayName: String {
        switch self {
        case .quarter: "1/4"
        case .eighth: "1/8"
        case .sixteenth: "1/16"
        }
    }
}

// MARK: - Media references

/// A file on disk, stored both as a path and as bookmark data so it survives
/// renames/moves. PulseDeck is not sandboxed, so plain bookmarks are used.
public struct MediaRef: Codable, Sendable, Equatable, Hashable {
    public var path: String
    public var bookmark: Data?

    public init(path: String, bookmark: Data? = nil) {
        self.path = path
        self.bookmark = bookmark
    }

    public init(url: URL) {
        self.path = url.path
        self.bookmark = try? url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
    }

    /// Resolves the bookmark (falling back to the path).
    public func resolveURL() -> URL {
        if let bookmark {
            var stale = false
            if let url = try? URL(resolvingBookmarkData: bookmark, options: [.withoutUI],
                                  relativeTo: nil, bookmarkDataIsStale: &stale) {
                return url
            }
        }
        return URL(fileURLWithPath: path)
    }

    public var fileName: String { (path as NSString).lastPathComponent }
}

public enum ClipContent: Codable, Sendable, Equatable, Hashable {
    case video(MediaRef)
    case image(MediaRef)
    case generator(GeneratorKind)

    public var mediaRef: MediaRef? {
        switch self {
        case .video(let m), .image(let m): m
        case .generator: nil
        }
    }

    public var generator: GeneratorKind? {
        if case .generator(let g) = self { return g }
        return nil
    }
}

// MARK: - Clip

/// Parameters for generators (visual and light). Unused fields are ignored by
/// generators that don't need them.
public struct GeneratorParams: Codable, Sendable, Equatable, Hashable {
    /// Primary / secondary hue, 0...1.
    public var hue1: Float = 0.58
    public var hue2: Float = 0.92
    /// Animation speed multiplier (0...4).
    public var speed: Float = 1
    /// Overall intensity (0...1).
    public var intensity: Float = 1

    // Light-mode parameters
    /// Number of "fixtures" a chase/sweep splits the screen into (1...32).
    public var fixtures: Int = 8
    /// true = fixtures are vertical bars side by side (chase runs horizontally);
    /// false = horizontal bars stacked (chase runs vertically).
    public var verticalFixtures: Bool = true
    public var chasePattern: ChasePattern = .leftToRight
    public var strobeRate: LightStrobeRate = .quarter
    /// White strobe/blinder (true) or colored using hue1/palette (false).
    public var white: Bool = true
    /// Change palette every N bars (0 = fixed hue1/hue2).
    public var paletteBars: Int = 4
    /// Colour saturation 0 (monochrome) ... 1 (full colour).
    public var saturation: Float = 1

    public init() {}

    /// Tolerant decoding: missing keys fall back to defaults so older show files keep loading.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = GeneratorParams()
        hue1 = try c.decodeIfPresent(Float.self, forKey: .hue1) ?? d.hue1
        hue2 = try c.decodeIfPresent(Float.self, forKey: .hue2) ?? d.hue2
        speed = try c.decodeIfPresent(Float.self, forKey: .speed) ?? d.speed
        intensity = try c.decodeIfPresent(Float.self, forKey: .intensity) ?? d.intensity
        fixtures = try c.decodeIfPresent(Int.self, forKey: .fixtures) ?? d.fixtures
        verticalFixtures = try c.decodeIfPresent(Bool.self, forKey: .verticalFixtures) ?? d.verticalFixtures
        chasePattern = try c.decodeIfPresent(ChasePattern.self, forKey: .chasePattern) ?? d.chasePattern
        strobeRate = try c.decodeIfPresent(LightStrobeRate.self, forKey: .strobeRate) ?? d.strobeRate
        white = try c.decodeIfPresent(Bool.self, forKey: .white) ?? d.white
        paletteBars = try c.decodeIfPresent(Int.self, forKey: .paletteBars) ?? d.paletteBars
        saturation = try c.decodeIfPresent(Float.self, forKey: .saturation) ?? d.saturation
    }
}

public struct Clip: Codable, Sendable, Equatable, Identifiable, Hashable {
    public var id: UUID = UUID()
    public var name: String
    public var content: ClipContent
    /// Playback speed (video), 0.1...4. Generators use `params.speed`.
    public var speed: Double = 1
    /// Beat-jump: every N beats jump to a seeded random cue point (0 = off; 1, 2, 4, 8, 16).
    public var beatJumpBeats: Int = 0
    /// Overrides the screen's fit mode for this clip (nil = use screen's).
    public var fitOverride: FitMode? = nil
    public var params: GeneratorParams = GeneratorParams()

    public init(name: String, content: ClipContent) {
        self.name = name
        self.content = content
    }

    public static func video(_ url: URL) -> Clip {
        Clip(name: url.deletingPathExtension().lastPathComponent, content: .video(MediaRef(url: url)))
    }

    public static func image(_ url: URL) -> Clip {
        Clip(name: url.deletingPathExtension().lastPathComponent, content: .image(MediaRef(url: url)))
    }

    public static func generator(_ kind: GeneratorKind) -> Clip {
        var c = Clip(name: kind.displayName, content: .generator(kind))
        if kind.isLight { c.params.paletteBars = 4 }
        return c
    }

    /// Builds a clip from a dropped file URL (video or image), or nil if unsupported.
    public static func fromFile(_ url: URL) -> Clip? {
        let ext = url.pathExtension.lowercased()
        if MediaTypes.video.contains(ext) { return .video(url) }
        if MediaTypes.image.contains(ext) { return .image(url) }
        return nil
    }
}

public enum MediaTypes {
    public static let video: Set<String> = ["mov", "mp4", "m4v", "hevc", "qt"]
    public static let image: Set<String> = ["png", "jpg", "jpeg", "heic", "tif", "tiff", "gif", "bmp", "webp"]
}

// MARK: - Layer

public struct Layer: Codable, Sendable, Equatable, Identifiable {
    public var id: UUID = UUID()
    public var name: String
    public var opacity: Float = 1
    public var blend: BlendMode = .normal
    public var bypass: Bool = false
    public var solo: Bool = false
    public var modSource: ModSource = .none
    /// 0...1: how strongly the mod source modulates opacity.
    public var modAmount: Float = 1
    /// Auto-advance every N bars (0 = off; 1, 2, 4, 8, 16).
    public var autoAdvanceBars: Int = 0
    public var advanceMode: AdvanceMode = .next
    /// One cell per column of every bank (`Show.totalColumns`, see Banks.swift).
    public var cells: [Clip?]
    /// The column the user (or autopilot) triggered; nil = layer clear.
    public var activeColumn: Int? = nil
    /// Incremented on every trigger (even re-triggering the same cell) so the
    /// renderer restarts the clip and auto-advance starts counting again.
    public var triggerSerial: Int = 0
    /// Bar position (BeatClock.bar) at the moment of the last trigger.
    public var triggerBar: Double = 0

    public init(name: String) {
        self.name = name
        self.cells = Array(repeating: nil, count: Show.columnCount)
    }
}

// MARK: - FX

public struct FXSettings: Codable, Sendable, Equatable {
    /// Zoom punch on each beat, 0...1.
    public var zoomPulse: Float = 0
    /// RGB split amount, 0...1 (kick-reactive).
    public var rgbSplit: Float = 0
    /// Kaleidoscope segments (0 = off, otherwise 2...16).
    public var kaleidoSegments: Int = 0
    public var mirror: MirrorMode = .off
    /// Static hue rotation, 0...1 turns.
    public var hueShift: Float = 0
    /// Hue rotation per bar, 0...1 turns.
    public var hueSpinPerBar: Float = 0
    public var strobe: StrobeFXRate = .off
    /// Invert colours every N beats (0 = off; 1, 2, 4, 8).
    public var invertEveryBeats: Int = 0
    /// Trails / feedback amount 0...0.97.
    public var trails: Float = 0
    /// Beat glitch slices, 0...1.
    public var glitch: Float = 0
    /// Sidechain "pump" (brightness ducks on the beat and recovers), 0...1.
    public var pump: Float = 0
    public var vignette: Float = 0.2
    /// Master brightness 0...2.
    public var brightness: Float = 1
    public var blackout: Bool = false

    // Extended FX (all 0 = off). Beat-reactive ones are gated by song dynamics.
    /// Neon edge outline (edge detection glowing in the image's colours), 0...1.
    public var edgeGlow: Float = 0
    /// Mosaic / pixelate; block size grows on the beat, 0...1.
    public var pixelate: Float = 0
    /// Posterize (fewer colour levels), 0...1.
    public var posterize: Float = 0
    /// Zoom / radial blur from the centre, punching on the kick, 0...1.
    public var radialBlur: Float = 0
    /// Water ripple rings from the centre on each beat, 0...1.
    public var ripple: Float = 0
    /// Swirl / twist distortion (direction flips every bar), 0...1.
    public var swirl: Float = 0
    /// Camera shake on the kick, 0...1.
    public var shake: Float = 0
    /// VHS tape: chroma bleed, tracking lines, noise, 0...1.
    public var vhs: Float = 0
    /// Film grain, 0...1.
    public var filmGrain: Float = 0
    /// Bloom / glow of bright areas, 0...1.
    public var bloom: Float = 0
    /// Duotone (luma mapped from `duotoneHue1` shadows to `duotoneHue2` highlights), 0...1 mix.
    public var duotone: Float = 0
    public var duotoneHue1: Float = 0.75
    public var duotoneHue2: Float = 0.12
    /// Halftone dots, 0...1 (dot size pulses on the kick).
    public var halftone: Float = 0
    /// Repeat the image in an N×N grid (0/1 = off, 2...4); cells flip mirrored.
    public var tile: Int = 0
    /// Lens: −1 pinch … 0 off … +1 fisheye (punches on the beat).
    public var fisheye: Float = 0
    /// Pixel-sort / melt: bright areas smear into vertical streaks (surges on the kick), 0...1.
    public var pixelSort: Float = 0
    /// Master desaturation toward black & white, 0...1.
    public var desaturate: Float = 0
    /// Contrast crush toward hard black/white, 0...1.
    public var contrast: Float = 0

    public init() {}

    /// Tolerant decoding: missing keys fall back to defaults so older show files keep loading.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = FXSettings()
        func v<T: Decodable>(_ k: CodingKeys, _ def: T) throws -> T { try c.decodeIfPresent(T.self, forKey: k) ?? def }
        zoomPulse = try v(.zoomPulse, d.zoomPulse)
        rgbSplit = try v(.rgbSplit, d.rgbSplit)
        kaleidoSegments = try v(.kaleidoSegments, d.kaleidoSegments)
        mirror = try v(.mirror, d.mirror)
        hueShift = try v(.hueShift, d.hueShift)
        hueSpinPerBar = try v(.hueSpinPerBar, d.hueSpinPerBar)
        strobe = try v(.strobe, d.strobe)
        invertEveryBeats = try v(.invertEveryBeats, d.invertEveryBeats)
        trails = try v(.trails, d.trails)
        glitch = try v(.glitch, d.glitch)
        pump = try v(.pump, d.pump)
        vignette = try v(.vignette, d.vignette)
        brightness = try v(.brightness, d.brightness)
        blackout = try v(.blackout, d.blackout)
        edgeGlow = try v(.edgeGlow, d.edgeGlow)
        pixelate = try v(.pixelate, d.pixelate)
        posterize = try v(.posterize, d.posterize)
        radialBlur = try v(.radialBlur, d.radialBlur)
        ripple = try v(.ripple, d.ripple)
        swirl = try v(.swirl, d.swirl)
        shake = try v(.shake, d.shake)
        vhs = try v(.vhs, d.vhs)
        filmGrain = try v(.filmGrain, d.filmGrain)
        bloom = try v(.bloom, d.bloom)
        duotone = try v(.duotone, d.duotone)
        duotoneHue1 = try v(.duotoneHue1, d.duotoneHue1)
        duotoneHue2 = try v(.duotoneHue2, d.duotoneHue2)
        halftone = try v(.halftone, d.halftone)
        tile = try v(.tile, d.tile)
        fisheye = try v(.fisheye, d.fisheye)
        pixelSort = try v(.pixelSort, d.pixelSort)
        desaturate = try v(.desaturate, d.desaturate)
        contrast = try v(.contrast, d.contrast)
    }
}

public struct FXPreset: Sendable, Identifiable {
    public var id: String { name }
    public var name: String
    public var fx: FXSettings

    public static let all: [FXPreset] = {
        func make(_ name: String, _ f: (inout FXSettings) -> Void) -> FXPreset {
            var s = FXSettings()
            f(&s)
            return FXPreset(name: name, fx: s)
        }
        return [
            make("Clean") { _ in },
            make("Pulse") { $0.zoomPulse = 0.5; $0.pump = 0.4 },
            make("Kaleido") { $0.kaleidoSegments = 6; $0.hueSpinPerBar = 0.05; $0.zoomPulse = 0.3 },
            make("Mirror Quad") { $0.mirror = .quad; $0.rgbSplit = 0.4 },
            make("Trails") { $0.trails = 0.85; $0.hueSpinPerBar = 0.1 },
            make("Glitch") { $0.glitch = 0.7; $0.rgbSplit = 0.6 },
            make("Invert 2") { $0.invertEveryBeats = 2; $0.zoomPulse = 0.3 },
            make("Strobe") { $0.strobe = .one; $0.pump = 0.3 },
            make("Pump RGB") { $0.pump = 0.7; $0.rgbSplit = 0.5; $0.vignette = 0.5 },
            make("Neon Edges") { $0.edgeGlow = 0.9; $0.bloom = 0.5; $0.zoomPulse = 0.2 },
            make("VHS Tape") { $0.vhs = 0.8; $0.filmGrain = 0.3; $0.vignette = 0.45 },
            make("Mosaic") { $0.pixelate = 0.7; $0.posterize = 0.4 },
            make("Zoom Blur") { $0.radialBlur = 0.75; $0.zoomPulse = 0.35 },
            make("Ripple") { $0.ripple = 0.7; $0.bloom = 0.3 },
            make("Swirl Trip") { $0.swirl = 0.6; $0.hueSpinPerBar = 0.08; $0.trails = 0.5 },
            make("Shake") { $0.shake = 0.7; $0.rgbSplit = 0.35; $0.zoomPulse = 0.3 },
            make("Bloom Dream") { $0.bloom = 0.85; $0.trails = 0.45; $0.vignette = 0.35 },
            make("Film Noir") { $0.duotone = 1; $0.duotoneHue1 = 0.6; $0.duotoneHue2 = 0.1; $0.filmGrain = 0.5; $0.vignette = 0.7 },
            make("Halftone Pop") { $0.halftone = 0.8; $0.posterize = 0.3 },
            make("Tiled") { $0.tile = 3; $0.zoomPulse = 0.25 },
            make("Fisheye Punch") { $0.fisheye = 0.6; $0.zoomPulse = 0.3 },
            make("Mono Grain") { $0.desaturate = 1; $0.contrast = 0.5; $0.filmGrain = 0.45; $0.vignette = 0.4 },
            make("Melt") { $0.pixelSort = 0.75; $0.desaturate = 0.8; $0.contrast = 0.3; $0.filmGrain = 0.2 },
            make("Thermal") { $0.duotone = 1; $0.duotoneHue1 = 0.68; $0.duotoneHue2 = 0.02; $0.posterize = 0.5; $0.bloom = 0.4 },
        ]
    }()
}

// MARK: - Screens

public struct LEDWallSettings: Codable, Sendable, Equatable {
    public var enabled: Bool = false
    /// Number of LEDs across the content width (32...128).
    public var ledsAcross: Int = 64
    public var round: Bool = true
    /// Dark gap between LEDs as a fraction of the pitch, 0...0.8.
    public var gap: Float = 0.3
    /// Bloom / glow amount 0...1.
    public var bloom: Float = 0.4
    /// Brightness boost 1...3.
    public var boost: Float = 1.4

    public init() {}
}

/// A multi-monitor video wall. When enabled, the ScreenConfig renders ONE big
/// canvas and each monitor gets its tile. `ScreenConfig.width/height` is then
/// the resolution of ONE tile (one monitor).
public struct WallSettings: Codable, Sendable, Equatable {
    public var enabled: Bool = false
    public var columns: Int = 2
    public var rows: Int = 1
    /// Physical gap between the active areas of two adjacent monitors (both bezels), mm.
    public var bezelMM: Float = 12
    /// Active-area size of one monitor in mm (defaults ≈ 27" 16:9).
    public var panelWidthMM: Float = 597
    public var panelHeightMM: Float = 336
    /// Target display per tile, row-major (columns × rows entries). nil = windowed.
    public var tileDisplayIDs: [UInt32?] = [nil, nil]
    /// Permanent identity of each tile's display (same order as `tileDisplayIDs`).
    public var tileDisplayUUIDs: [String?] = [nil, nil]

    public init() {}

    /// Tolerant decoding: missing keys fall back to defaults so older show files keep loading.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = WallSettings()
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? d.enabled
        columns = try c.decodeIfPresent(Int.self, forKey: .columns) ?? d.columns
        rows = try c.decodeIfPresent(Int.self, forKey: .rows) ?? d.rows
        bezelMM = try c.decodeIfPresent(Float.self, forKey: .bezelMM) ?? d.bezelMM
        panelWidthMM = try c.decodeIfPresent(Float.self, forKey: .panelWidthMM) ?? d.panelWidthMM
        panelHeightMM = try c.decodeIfPresent(Float.self, forKey: .panelHeightMM) ?? d.panelHeightMM
        tileDisplayIDs = try c.decodeIfPresent([UInt32?].self, forKey: .tileDisplayIDs) ?? d.tileDisplayIDs
        tileDisplayUUIDs = try c.decodeIfPresent([String?].self, forKey: .tileDisplayUUIDs) ?? d.tileDisplayUUIDs
    }

    public var tileCount: Int { max(1, columns) * max(1, rows) }
}

public struct ScreenConfig: Codable, Sendable, Equatable, Identifiable {
    public var id: UUID = UUID()
    public var name: String
    public var enabled: Bool = true
    /// Content resolution (what the audience sees, before output rotation).
    public var width: Int
    public var height: Int
    /// Target display (CGDirectDisplayID) — nil means a normal window on the main display.
    /// macOS reuses these ids; look displays up with `assignedDisplay(in:)`, never by this id alone.
    public var displayID: UInt32? = nil
    public var displayName: String? = nil
    /// Permanent identity of the target display (nil in older show files).
    public var displayUUID: String? = nil
    public var fullscreen: Bool = false
    public var rotation: OutputRotation = .r0
    public var fit: FitMode = .cover
    /// Crop controls: pan -1...1, zoom 1...4 (applied to clip content).
    public var panX: Float = 0
    public var panY: Float = 0
    public var zoom: Float = 1
    /// Which layers this screen shows (one entry per layer; missing = shown).
    public var layerMask: [Bool] = Array(repeating: true, count: Show.layerCount)
    public var led: LEDWallSettings = LEDWallSettings()
    public var wall: WallSettings = WallSettings()
    /// Where this screen sits on the shared Stage canvas (see `StageSettings`).
    /// When `Show.stage.enabled` and this is non-nil, the screen shows its patch of
    /// the stage instead of rendering its own composition; its own fit/pan/zoom/
    /// layerMask are then ignored (the stage's are used), while `rotation` and
    /// `led` still apply on output.
    public var stageRegion: StageRegion? = nil
    /// Picture size typed in by the user (nil = use what the display reports, see `realWorldSize`).
    public var physicalSize: PhysicalSize? = nil
    /// Surfaces, warps, masks and edge blends (see ProjectionMapping.swift). nil = the plain picture.
    public var projection: ProjectionMapping? = nil

    public init(name: String, width: Int, height: Int) {
        self.name = name
        self.width = width
        self.height = height
    }

    /// Tolerant decoding: missing keys fall back to defaults so older show files keep loading.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = ScreenConfig(name: "Screen", width: 1920, height: 1080)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? d.name
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? d.enabled
        width = try c.decodeIfPresent(Int.self, forKey: .width) ?? d.width
        height = try c.decodeIfPresent(Int.self, forKey: .height) ?? d.height
        displayID = try c.decodeIfPresent(UInt32.self, forKey: .displayID)
        displayName = try c.decodeIfPresent(String.self, forKey: .displayName)
        displayUUID = try c.decodeIfPresent(String.self, forKey: .displayUUID)
        fullscreen = try c.decodeIfPresent(Bool.self, forKey: .fullscreen) ?? d.fullscreen
        rotation = try c.decodeIfPresent(OutputRotation.self, forKey: .rotation) ?? d.rotation
        fit = try c.decodeIfPresent(FitMode.self, forKey: .fit) ?? d.fit
        panX = try c.decodeIfPresent(Float.self, forKey: .panX) ?? d.panX
        panY = try c.decodeIfPresent(Float.self, forKey: .panY) ?? d.panY
        zoom = try c.decodeIfPresent(Float.self, forKey: .zoom) ?? d.zoom
        layerMask = try c.decodeIfPresent([Bool].self, forKey: .layerMask) ?? d.layerMask
        led = try c.decodeIfPresent(LEDWallSettings.self, forKey: .led) ?? d.led
        wall = try c.decodeIfPresent(WallSettings.self, forKey: .wall) ?? d.wall
        stageRegion = try c.decodeIfPresent(StageRegion.self, forKey: .stageRegion)
        physicalSize = try c.decodeIfPresent(PhysicalSize.self, forKey: .physicalSize)
        // A mapping that can't be read must not keep the show from opening.
        projection = try? c.decodeIfPresent(ProjectionMapping.self, forKey: .projection)
    }

    public var aspect: Double { Double(width) / Double(max(height, 1)) }

    /// Pixel size presented to the display (after rotation).
    public var outputPixelSize: (width: Int, height: Int) {
        rotation.swapsAxes ? (height, width) : (width, height)
    }
}

public struct ResolutionPreset: Sendable, Identifiable, Hashable {
    public var id: String { name }
    public var name: String
    public var width: Int
    public var height: Int

    public static let all: [ResolutionPreset] = [
        .init(name: "1920×1080 (HD)", width: 1920, height: 1080),
        .init(name: "1080×1920 (Vertical HD)", width: 1080, height: 1920),
        .init(name: "3840×2160 (4K)", width: 3840, height: 2160),
        .init(name: "2160×3840 (Vertical 4K)", width: 2160, height: 3840),
        .init(name: "1280×720 (720p)", width: 1280, height: 720),
    ]
}

/// Pure geometry for multi-monitor walls (shared by renderer and UI).
public enum WallLayout {
    /// Size of the full virtual canvas in pixels, including the hidden bezel strips.
    public static func canvasSize(tileWidth: Int, tileHeight: Int, wall: WallSettings) -> (width: Int, height: Int) {
        let cols = max(1, wall.columns), rows = max(1, wall.rows)
        let bx = bezelPixelsX(tileWidth: tileWidth, wall: wall)
        let by = bezelPixelsY(tileHeight: tileHeight, wall: wall)
        let w = Double(cols * tileWidth) + Double(cols - 1) * bx
        let h = Double(rows * tileHeight) + Double(rows - 1) * by
        return (Int(w.rounded()), Int(h.rounded()))
    }

    // Whole pixels, so every display of the wall shows the canvas pixel for pixel and the last one ends at its edge.
    public static func bezelPixelsX(tileWidth: Int, wall: WallSettings) -> Double {
        (Double(wall.bezelMM) / Double(max(wall.panelWidthMM, 1)) * Double(tileWidth)).rounded()
    }

    public static func bezelPixelsY(tileHeight: Int, wall: WallSettings) -> Double {
        (Double(wall.bezelMM) / Double(max(wall.panelHeightMM, 1)) * Double(tileHeight)).rounded()
    }

    /// Normalized (0...1, top-left origin) rect of tile (column, row) inside the canvas.
    public static func tileRect(column: Int, row: Int, tileWidth: Int, tileHeight: Int, wall: WallSettings) -> CGRect {
        let canvas = canvasSize(tileWidth: tileWidth, tileHeight: tileHeight, wall: wall)
        let bx = bezelPixelsX(tileWidth: tileWidth, wall: wall)
        let by = bezelPixelsY(tileHeight: tileHeight, wall: wall)
        let x = Double(column) * (Double(tileWidth) + bx)
        let y = Double(row) * (Double(tileHeight) + by)
        let cw = Double(max(canvas.width, 1)), ch = Double(max(canvas.height, 1))
        return CGRect(x: x / cw, y: y / ch, width: Double(tileWidth) / cw, height: Double(tileHeight) / ch)
    }
}

// MARK: - Audio settings

public enum AudioSourceKind: String, Codable, CaseIterable, Sendable, Identifiable {
    case processTap, screenCapture, inputDevice, microphone, file, testBeat
    public var id: String { rawValue }
    public var displayName: String {
        switch self {
        case .processTap: "App audio tap"
        case .screenCapture: "ScreenCaptureKit"
        case .inputDevice: "Input device"
        case .microphone: "Microphone"
        case .file: "Audio file"
        case .testBeat: "Test beat"
        }
    }
}

public enum TapTarget: String, Codable, CaseIterable, Sendable, Identifiable {
    case spotify, allSystem
    public var id: String { rawValue }
    public static let spotifyBundleID = "com.spotify.client"
    public var displayName: String {
        switch self {
        case .spotify: "Spotify only"
        case .allSystem: "All system audio"
        }
    }
}

public struct AudioSettings: Codable, Sendable, Equatable {
    public var source: AudioSourceKind = .processTap
    /// Used by .processTap and .screenCapture.
    public var tapTarget: TapTarget = .spotify
    /// CoreAudio device UID for .inputDevice.
    public var inputDeviceUID: String? = nil
    /// CoreAudio device UID for .microphone (nil = the built-in mic, or the default input without one).
    public var micDeviceUID: String? = nil
    /// .microphone: let the gain follow the music level.
    public var micAutoGain: Bool = true
    /// .microphone: gain in dB when `micAutoGain` is off (−20...+40).
    public var micGainDb: Double = 0
    /// File for .file.
    public var file: MediaRef? = nil
    /// BPM for .testBeat.
    public var testBPM: Double = 126
    /// Tempo search range.
    public var bpmMin: Double = 80
    public var bpmMax: Double = 160
    /// Latency compensation in milliseconds (−200...+500).
    public var latencyMs: Double = 0
    /// Start audio automatically on launch.
    public var autoStart: Bool = true
    /// Hold tempo + phase while in a breakdown / build-up (no kick to track),
    /// so the beat grid doesn't drift before the drop.
    public var holdTempoInBreakdowns: Bool = true
    /// Song-section detection sensitivity 0 (only obvious breakdowns) ... 1 (twitchy).
    public var sectionSensitivity: Float = 0.5
    /// What drives tempo and beat phase (experimental: anything but `.audio`).
    public var tempoSource: TempoSourceKind = .audio
    /// PRO DJ LINK player to follow; nil = automatic.
    public var proDJLinkPlayer: Int? = nil

    public init() {}

    /// Tolerant decoding: missing keys fall back to defaults so older show files keep loading.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = AudioSettings()
        source = try c.decodeIfPresent(AudioSourceKind.self, forKey: .source) ?? d.source
        tapTarget = try c.decodeIfPresent(TapTarget.self, forKey: .tapTarget) ?? d.tapTarget
        inputDeviceUID = try c.decodeIfPresent(String.self, forKey: .inputDeviceUID)
        micDeviceUID = try c.decodeIfPresent(String.self, forKey: .micDeviceUID)
        micAutoGain = try c.decodeIfPresent(Bool.self, forKey: .micAutoGain) ?? d.micAutoGain
        micGainDb = try c.decodeIfPresent(Double.self, forKey: .micGainDb) ?? d.micGainDb
        file = try c.decodeIfPresent(MediaRef.self, forKey: .file)
        testBPM = try c.decodeIfPresent(Double.self, forKey: .testBPM) ?? d.testBPM
        bpmMin = try c.decodeIfPresent(Double.self, forKey: .bpmMin) ?? d.bpmMin
        bpmMax = try c.decodeIfPresent(Double.self, forKey: .bpmMax) ?? d.bpmMax
        latencyMs = try c.decodeIfPresent(Double.self, forKey: .latencyMs) ?? d.latencyMs
        autoStart = try c.decodeIfPresent(Bool.self, forKey: .autoStart) ?? d.autoStart
        holdTempoInBreakdowns = try c.decodeIfPresent(Bool.self, forKey: .holdTempoInBreakdowns) ?? d.holdTempoInBreakdowns
        sectionSensitivity = try c.decodeIfPresent(Float.self, forKey: .sectionSensitivity) ?? d.sectionSensitivity
        // A source this version doesn't know (a newer show file) falls back to audio.
        tempoSource = (try? c.decodeIfPresent(TempoSourceKind.self, forKey: .tempoSource)) ?? d.tempoSource
        proDJLinkPlayer = try c.decodeIfPresent(Int.self, forKey: .proDJLinkPlayer)
    }
}

// MARK: - Safety / autopilot

public struct SafetySettings: Codable, Sendable, Equatable {
    /// Global photosensitivity strobe limiter (applies to strobe FX, light
    /// strobe/blinder/chase flashes, invert, color flash and FLASH).
    public var strobeLimiterEnabled: Bool = true
    public var maxFlashesPerSecond: Float = 3

    public init() {}
}

/// How Auto VJ picks the clips it plays.
public enum AutoClipMode: String, Codable, CaseIterable, Sendable, Identifiable {
    /// Trigger whole columns (only columns enabled in `columnPool`).
    case columns
    /// Each layer independently picks one of its selected cells (`cellPool`) →
    /// new combinations every change.
    case mixLayers
    public var id: String { rawValue }
    public var displayName: String {
        switch self {
        case .columns: "Whole columns"
        case .mixLayers: "Mix layers"
        }
    }
}

public enum AutoOrder: String, Codable, CaseIterable, Sendable, Identifiable {
    case sequential, random
    /// Like random, but follows the music: calm picks (Chill/Deep looks, low-FX
    /// presets) in breakdowns, intense picks right after drops.
    case followEnergy
    public var id: String { rawValue }
    public var displayName: String {
        switch self {
        case .sequential: "In order"
        case .random: "Random"
        case .followEnergy: "Follow the energy"
        }
    }
}

/// Which banks Auto VJ picks from.
public enum AutoBankMode: String, Codable, CaseIterable, Sendable, Identifiable {
    /// The bank a clip was last triggered from. Looking at another bank changes nothing.
    case playing
    /// Every bank.
    case all
    public var id: String { rawValue }
    public var displayName: String {
        switch self {
        case .playing: "Playing bank"
        case .all: "All banks"
        }
    }
}

/// Auto VJ ("autopilot"): rotates through the clips, layers and FX the user
/// pre-selected, locked to bars and drops. Driven by AppModel on bar lines.
public struct AutopilotSettings: Codable, Sendable, Equatable {
    public var enabled: Bool = false
    /// Change clips every N bars (4, 8, 16, 32).
    public var everyBars: Int = 8
    public var changeColumns: Bool = true
    public var changeFX: Bool = true

    // Clips
    public var clipMode: AutoClipMode = .columns
    public var bankMode: AutoBankMode = .playing
    /// Columns Auto VJ may trigger (one entry per column of every bank).
    public var columnPool: [Bool] = Array(repeating: true, count: Show.columnCount)
    /// Cells Auto VJ may use in `.mixLayers` mode: [layer][column].
    public var cellPool: [[Bool]] = Array(repeating: Array(repeating: true, count: Show.columnCount), count: Show.layerCount)
    public var order: AutoOrder = .random

    // FX
    /// Change FX every N bars (independent of clips; 4, 8, 16, 32).
    public var fxEveryBars: Int = 16
    /// Names of `FXPreset.all` entries Auto VJ may use. Empty = all presets.
    public var fxPool: [String] = []
    /// Use a column's Genre-Look FX scene when that column is triggered (instead of a pool preset).
    public var preferColumnScenes: Bool = true
    /// Slowly drift the master hue shift.
    public var hueDrift: Bool = false

    // Layers
    /// Every `layerShuffleEveryBars`, randomly bypass some of the layers in
    /// `layerPool` (always keeping at least one visible) for variety.
    public var layerShuffle: Bool = false
    public var layerShuffleEveryBars: Int = 8
    public var layerPool: [Bool] = Array(repeating: true, count: Show.layerCount)

    // Music
    /// Also change clips (and FX) right on a detected drop.
    public var changeOnDrop: Bool = true

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = AutopilotSettings()
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? d.enabled
        everyBars = try c.decodeIfPresent(Int.self, forKey: .everyBars) ?? d.everyBars
        changeColumns = try c.decodeIfPresent(Bool.self, forKey: .changeColumns) ?? d.changeColumns
        changeFX = try c.decodeIfPresent(Bool.self, forKey: .changeFX) ?? d.changeFX
        clipMode = try c.decodeIfPresent(AutoClipMode.self, forKey: .clipMode) ?? d.clipMode
        bankMode = try c.decodeIfPresent(AutoBankMode.self, forKey: .bankMode) ?? d.bankMode
        columnPool = try c.decodeIfPresent([Bool].self, forKey: .columnPool) ?? d.columnPool
        cellPool = try c.decodeIfPresent([[Bool]].self, forKey: .cellPool) ?? d.cellPool
        order = try c.decodeIfPresent(AutoOrder.self, forKey: .order) ?? d.order
        fxEveryBars = try c.decodeIfPresent(Int.self, forKey: .fxEveryBars) ?? d.fxEveryBars
        fxPool = try c.decodeIfPresent([String].self, forKey: .fxPool) ?? d.fxPool
        preferColumnScenes = try c.decodeIfPresent(Bool.self, forKey: .preferColumnScenes) ?? d.preferColumnScenes
        hueDrift = try c.decodeIfPresent(Bool.self, forKey: .hueDrift) ?? d.hueDrift
        layerShuffle = try c.decodeIfPresent(Bool.self, forKey: .layerShuffle) ?? d.layerShuffle
        layerShuffleEveryBars = try c.decodeIfPresent(Int.self, forKey: .layerShuffleEveryBars) ?? d.layerShuffleEveryBars
        layerPool = try c.decodeIfPresent([Bool].self, forKey: .layerPool) ?? d.layerPool
        changeOnDrop = try c.decodeIfPresent(Bool.self, forKey: .changeOnDrop) ?? d.changeOnDrop
    }

    /// Repairs pool sizes. New layers and columns start out in the pools.
    public func normalized(layers: Int = Show.layerCount, columns: Int = Show.columnCount) -> AutopilotSettings {
        var a = self
        func fit(_ v: [Bool], _ n: Int) -> [Bool] {
            var v = v
            while v.count < n { v.append(true) }
            return Array(v.prefix(n))
        }
        a.columnPool = fit(a.columnPool, columns)
        a.layerPool = fit(a.layerPool, layers)
        var cp = a.cellPool
        while cp.count < layers { cp.append(Array(repeating: true, count: columns)) }
        a.cellPool = Array(cp.prefix(layers)).map { fit($0, columns) }
        return a
    }
}

// MARK: - Show

/// The complete, persisted state of a show (Codable JSON).
public struct Show: Codable, Sendable, Equatable {
    /// Layers a new show starts with, and the fewest it can have.
    public static let layerCount = 4
    public static let maxLayerCount = 8
    /// Columns per bank.
    public static let columnCount = 8
    /// Most banks the UI lets you add (a file with more still loads in full).
    public static let maxBankCount = 32

    public var version: Int = 1
    public var name: String = "Untitled Show"
    /// `layerCount`...`maxLayerCount` layers. Index 0 is the BOTTOM layer; the last layer composites on top.
    public var layers: [Layer]
    /// Pages of `columnCount` columns; at least one (see Banks.swift).
    public var banks: [Bank] = [Bank(name: "Bank 1")]
    /// The bank the grid shows and keys 1–8 act on. Never affects what is playing.
    public var visibleBank: Int = 0
    public var fx: FXSettings = FXSettings()
    public var screens: [ScreenConfig]
    public var audio: AudioSettings = AudioSettings()
    public var safety: SafetySettings = SafetySettings()
    public var autopilot: AutopilotSettings = AutopilotSettings()
    /// Shared Stage canvas that several screens map onto (spanning animations).
    public var stage: StageSettings = StageSettings()
    /// Optional master-FX "scene" per column (one entry per column of every bank). When the
    /// user triggers a column that has one, the master FX switch to it (keeping
    /// brightness and blackout). Set by applying a Genre Look to a column.
    public var columnFX: [FXSettings?] = Array(repeating: nil, count: Show.columnCount)
    /// Name of the Genre Look applied to each column, for labelling (nil = none).
    public var columnLooks: [String?] = Array(repeating: nil, count: Show.columnCount)
    /// Automatic reactions to breakdowns, build-ups and drops.
    public var dynamics: DynamicsSettings = DynamicsSettings()

    public init(layers: [Layer], screens: [ScreenConfig]) {
        self.layers = layers
        self.screens = screens
    }

    /// Tolerant decoding: missing keys fall back to defaults so older show files keep loading.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decodeIfPresent(Int.self, forKey: .version) ?? 1
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? "Untitled Show"
        layers = try c.decodeIfPresent([Layer].self, forKey: .layers) ?? []
        let savedBanks = try c.decodeIfPresent([Bank].self, forKey: .banks) ?? []
        if !savedBanks.isEmpty { banks = savedBanks }   // none before banks existed: one bank
        visibleBank = try c.decodeIfPresent(Int.self, forKey: .visibleBank) ?? 0
        fx = try c.decodeIfPresent(FXSettings.self, forKey: .fx) ?? FXSettings()
        screens = try c.decodeIfPresent([ScreenConfig].self, forKey: .screens) ?? []
        audio = try c.decodeIfPresent(AudioSettings.self, forKey: .audio) ?? AudioSettings()
        safety = try c.decodeIfPresent(SafetySettings.self, forKey: .safety) ?? SafetySettings()
        autopilot = try c.decodeIfPresent(AutopilotSettings.self, forKey: .autopilot) ?? AutopilotSettings()
        stage = try c.decodeIfPresent(StageSettings.self, forKey: .stage) ?? StageSettings()
        columnFX = try c.decodeIfPresent([FXSettings?].self, forKey: .columnFX) ?? Array(repeating: nil, count: Show.columnCount)
        columnLooks = try c.decodeIfPresent([String?].self, forKey: .columnLooks) ?? Array(repeating: nil, count: Show.columnCount)
        dynamics = try c.decodeIfPresent(DynamicsSettings.self, forKey: .dynamics) ?? DynamicsSettings()
    }

    public static func makeDefault() -> Show {
        var layers = (0..<layerCount).map { Layer(name: "Layer \($0 + 1)") }
        // A few generators so a fresh install shows something immediately.
        layers[0].cells[0] = .generator(.plasma)
        layers[0].cells[1] = .generator(.tunnel)
        layers[0].cells[2] = .generator(.warpStars)
        layers[0].cells[3] = .generator(.lightChase)
        layers[1].cells[0] = .generator(.beatRings)
        layers[1].cells[1] = .generator(.lasers)
        layers[1].cells[2] = .generator(.spectrum)
        layers[1].cells[3] = .generator(.lightStrobe)
        layers[1].blend = .add
        layers[0].activeColumn = 0
        let screen = ScreenConfig(name: "Main", width: 1920, height: 1080)
        return Show(layers: layers, screens: [screen])
    }

    /// Repairs array sizes after decoding older/foreign files.
    public func normalized() -> Show {
        var s = self
        while s.layers.count < Show.layerCount { s.layers.append(Layer(name: "Layer \(s.layers.count + 1)")) }
        if s.layers.count > Show.maxLayerCount { s.layers = Array(s.layers.prefix(Show.maxLayerCount)) }
        // Enough banks for every stored cell, so nothing is ever cut off.
        let widest = s.layers.map(\.cells.count).max() ?? 0
        while s.totalColumns < widest || s.banks.isEmpty { s.banks.append(Bank(name: "Bank \(s.banks.count + 1)")) }
        let columns = s.totalColumns
        s.visibleBank = min(max(s.visibleBank, 0), s.banks.count - 1)
        // Playheads, decoders and the UI are keyed by these ids.
        var seen = Set<UUID>()
        for i in s.layers.indices where !seen.insert(s.layers[i].id).inserted { s.layers[i].id = UUID() }
        for i in s.banks.indices where !seen.insert(s.banks[i].id).inserted { s.banks[i].id = UUID() }
        for i in s.layers.indices {
            while s.layers[i].cells.count < columns { s.layers[i].cells.append(nil) }
            if let a = s.layers[i].activeColumn, !(0..<columns).contains(a) { s.layers[i].activeColumn = nil }
        }
        func fit<T>(_ a: [T?]) -> [T?] {
            var a = a
            while a.count < columns { a.append(nil) }
            return a.count == columns ? a : Array(a.prefix(columns))
        }
        func fitMask(_ mask: [Bool]) -> [Bool] {
            Array((mask + Array(repeating: true, count: max(0, s.layers.count - mask.count))).prefix(s.layers.count))
        }
        s.autopilot = s.autopilot.normalized(layers: s.layers.count, columns: columns)
        s.columnFX = fit(s.columnFX)
        s.columnLooks = fit(s.columnLooks)
        s.stage.layerMask = fitMask(s.stage.layerMask)
        let layerIDs = Set(s.layers.map(\.id))
        for i in s.screens.indices {
            s.screens[i].layerMask = fitMask(s.screens[i].layerMask)
            if let p = s.screens[i].projection { s.screens[i].projection = p.sanitized(layers: layerIDs) }
            var w = s.screens[i].wall
            w.columns = max(1, w.columns); w.rows = max(1, w.rows)
            w.fitTiles()
            s.screens[i].wall = w
        }
        return s
    }
}
