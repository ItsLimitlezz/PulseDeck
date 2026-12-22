import simd

// Swift mirrors of the MSL uniform structs in `ShaderCommon.swift`.
// Layout rule: a leading SIMD2/SIMD4 followed only by 4-byte scalars, so the
// Swift and MSL layouts are identical. Keep the field order in sync with MSL.

/// Generator layer uniforms (`GenU` in MSL). 136 bytes.
struct GenU {
    var res: SIMD2<Float> = .zero
    var time: Float = 0
    var gtime: Float = 0
    var beat: Float = 0
    var phase: Float = 0
    var bar: Float = 0
    var barPhase: Float = 0
    var beatCount: Int32 = 0
    var barCount: Int32 = 0
    var bass: Float = 0
    var mid: Float = 0
    var high: Float = 0
    var level: Float = 0
    var kick: Float = 0
    var bpm: Float = 120
    var hue1: Float = 0
    var hue2: Float = 0
    var speed: Float = 1
    var intensity: Float = 1
    var fixtures: Int32 = 8
    var vertical: Int32 = 1
    var pattern: Int32 = 0
    var white: Int32 = 1
    var paletteBars: Int32 = 4
    var flashRate: Float = 0
    var flashSec: Float = 1000
    var flashPeriod: Float = 1
    var flashIndex: Int32 = 0
    var seed: Float = 0
    var clipBeat: Float = 0
    var opacity: Float = 1
    var blend: Int32 = 0
    /// 0 = monochrome … 1 = full colour (applied after every generator).
    var saturation: Float = 1
    /// Song build-up progress 0…1 (DynamicsState.buildup).
    var buildup: Float = 0
    /// 1 = hard flashes allowed, 0 = suppressed by song dynamics (breakdown / gap).
    var flashGain: Float = 1
}

/// Video/image layer uniforms (`MediaU`). 40 bytes.
struct MediaU {
    var res: SIMD2<Float> = .zero
    var uvScale: SIMD2<Float> = .one
    var uvCenter: SIMD2<Float> = SIMD2(0.5, 0.5)
    var opacity: Float = 1
    var blend: Int32 = 0
    var srcRot: Int32 = 0
    var pad0: Float = 0
}

/// Master FX uniforms (`FXU`). 200 bytes.
struct FXU {
    var res: SIMD2<Float> = .zero
    var zoom: Float = 1
    var rgbSplit: Float = 0
    var kaleido: Int32 = 0
    var mirror: Int32 = 0
    var kaleidoRot: Float = 0
    var hueAngle: Float = 0
    var strobe: Float = 0
    var invert: Float = 0
    var trails: Float = 0
    var glitch: Float = 0
    var glitchSeed: Float = 0
    var pump: Float = 1
    var vignette: Float = 0
    var brightness: Float = 1
    var flash: Float = 0
    var blackout: Float = 0
    var time: Float = 0
    var kick: Float = 0
    // Extended FX (0 = off)
    var edgeGlow: Float = 0
    var pixelSize: Float = 0
    var posterLevels: Float = 0
    var radialBlur: Float = 0
    var ripple: Float = 0
    var rippleAge: Float = 0
    var swirl: Float = 0
    var shakeRot: Float = 0
    var shakeOff: SIMD2<Float> = .zero
    var vhs: Float = 0
    var grain: Float = 0
    var bloom: Float = 0
    var duotone: Float = 0
    var duoHue1: Float = 0
    var duoHue2: Float = 0
    var halftone: Float = 0
    var halftoneCell: Float = 8
    var halftoneScale: Float = 1
    var tile: Int32 = 0
    var fisheye: Float = 0
    var pixelSort: Float = 0
    var sortStep: Float = 0
    var desaturate: Float = 0
    var contrast: Float = 0
    var pad0: Float = 0
    var bloomDir: SIMD2<Float> = .zero
}

/// LED wall look uniforms (`LEDU`). 32 bytes.
struct LEDU {
    var res: SIMD2<Float> = .zero
    var ledsAcross: Float = 64
    var rows: Float = 36
    var round: Int32 = 1
    var gap: Float = 0.3
    var bloom: Float = 0.4
    var boost: Float = 1.4
}

/// Present pass uniforms (`PresentU`). 48 bytes.
struct PresentU {
    /// Destination rect inside the drawable, normalized (x, y, w, h), top-left origin.
    var dst: SIMD4<Float> = SIMD4(0, 0, 1, 1)
    /// Source rect inside the content texture, normalized (x, y, w, h).
    var src: SIMD4<Float> = SIMD4(0, 0, 1, 1)
    /// 0 / 1 / 2 / 3 = 0° / 90° / 180° / 270° clockwise.
    var rotation: Int32 = 0
    var pad0: Int32 = 0
    var pad1: Int32 = 0
    var pad2: Int32 = 0
}

/// Stage patch sampling (`StageU`): stageUV = (m.x·u + m.z·v + t.x, m.y·u + m.w·v + t.y). 32 bytes.
struct StageU {
    var m: SIMD4<Float> = SIMD4(1, 0, 0, 1)
    var t: SIMD2<Float> = .zero
    var pad: SIMD2<Float> = .zero
}

/// Identification test pattern (`PatternU`). 112 bytes.
struct PatternU {
    /// Content uv → grid space (stage or content pixels, origin in the middle): g = (m.x·u + m.z·v, m.y·u + m.w·v) + t.
    var m: SIMD4<Float> = SIMD4(1, 0, 0, 1)
    /// Wall tile pitch (x, y) and size (z, w) in content pixels.
    var tile: SIMD4<Float> = .zero
    /// Label plate: centre (x, y) from the tile's middle and size (z, w), in the tile's upright frame.
    var plate: SIMD4<Float> = .zero
    var t: SIMD2<Float> = .zero
    var res: SIMD2<Float> = .zero
    /// Half the stage / canvas size in grid space.
    var half: SIMD2<Float> = .zero
    var cell: Float = 100
    /// 0 = black (blackout).
    var gain: Float = 1
    var columns: Int32 = 1
    var rows: Int32 = 1
    /// Clockwise quarter turns from the tile's own top to upright.
    var quarter: Int32 = 0
    /// 1 = several screens or tiles share the grid: draw the diagonals that cross all of them.
    var shared: Int32 = 0
    /// 1 = magenta leads, 0 = cyan leads.
    var magenta: Int32 = 0
    var pad0: Int32 = 0
}

/// Preview outline overlay (`OutlineU`). 32 bytes.
struct OutlineU {
    var dst: SIMD4<Float> = SIMD4(0, 0, 1, 1)
    var count: Int32 = 0
    var pad0: Int32 = 0
    var pad1: Int32 = 0
    var pad2: Int32 = 0
}

/// Inverse region transform for outlines (`RegionInv`): local = (a.xyz·[s,1], b.xyz·[s,1]). 48 bytes.
struct RegionInv {
    var a: SIMD4<Float> = .zero
    var b: SIMD4<Float> = .zero
    var color: SIMD4<Float> = .zero
}

/// One surface of a projection mapping (`SurfaceU`), for both shader stages. 128 bytes.
struct SurfaceU {
    /// Flat picture position → position in the drawable (0...1, top left), homogeneous. w is unused.
    var r0: SIMD4<Float> = SIMD4(1, 0, 0, 0)
    var r1: SIMD4<Float> = SIMD4(0, 1, 0, 0)
    var r2: SIMD4<Float> = SIMD4(0, 0, 1, 0)
    /// Part of the source texture (x, y, w, h).
    var crop: SIMD4<Float> = SIMD4(0, 0, 1, 1)
    /// Edge blend widths: left, right, top, bottom. All 0 = none.
    var blend: SIMD4<Float> = .zero
    /// `MappingSurface.proportions`.
    var proportions: SIMD2<Float> = .one
    /// Source texture size in pixels.
    var size: SIMD2<Float> = .one
    var curve: Float = 2
    var gamma: Float = 2.2
    var black: Float = 0
    var maskCount: Int32 = 0
    /// 0 = picture, 1 / 2 / 3 = `BlendHelper` lines / gray / black.
    var helper: Int32 = 0
    /// Colour of the helper lines: 1 = magenta, 0 = cyan.
    var magenta: Int32 = 0
    /// Grid pieces per direction.
    var columns: Int32 = 1
    var rows: Int32 = 1
}

/// One mask of a surface (`MaskU`); its points are in a separate buffer. 16 bytes.
struct MaskU {
    var start: Int32 = 0
    var count: Int32 = 0
    /// 0 = add, 1 = subtract.
    var mode: Int32 = 0
    var softness: Float = 0
}

/// A corner of an alignment line or handle (`AidV`): position in the drawable, 0...1. 32 bytes.
struct AidV {
    var position: SIMD4<Float> = .zero
    var color: SIMD4<Float> = .one
}
