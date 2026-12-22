// MSL shared by every pass: uniform structs, the full-screen vertex shader,
// colour / noise helpers, the built-in light palettes and the layer blender.
// SwiftPM does not compile .metal files, so the source lives in Swift strings
// and is compiled at runtime with `device.makeLibrary(source:options:)`.

enum ShaderSource {
    /// Complete library source, in dependency order.
    static var all: String { common + generators + lights + genres + genres2 + genres3 + post + projection }
}

extension ShaderSource {
    static let common = #"""
#include <metal_stdlib>
using namespace metal;

// ---------------------------------------------------------------- uniforms
// Keep in sync with Uniforms.swift.
struct GenU {
    float2 res;
    float time; float gtime; float beat; float phase; float bar; float barPhase;
    int beatCount; int barCount;
    float bass; float mid; float high; float level; float kick; float bpm;
    float hue1; float hue2; float speed; float intensity;
    int fixtures; int vertical; int pattern; int white; int paletteBars;
    float flashRate; float flashSec; float flashPeriod; int flashIndex;
    float seed; float clipBeat; float opacity; int blend;
    float saturation; float buildup; float flashGain;
};

struct MediaU {
    float2 res; float2 uvScale; float2 uvCenter;
    float opacity; int blend; int srcRot; float pad0;
};

struct FXU {
    float2 res;
    float zoom; float rgbSplit;
    int kaleido; int mirror;
    float kaleidoRot; float hueAngle;
    float strobe; float invert;
    float trails; float glitch;
    float glitchSeed; float pump;
    float vignette; float brightness;
    float flash; float blackout;
    float time; float kick;
    float edgeGlow; float pixelSize; float posterLevels; float radialBlur;
    float ripple; float rippleAge; float swirl; float shakeRot;
    float2 shakeOff; float vhs; float grain;
    float bloom; float duotone; float duoHue1; float duoHue2;
    float halftone; float halftoneCell; float halftoneScale; int tile;
    float fisheye; float pixelSort; float sortStep; float desaturate;
    float contrast; float pad0; float2 bloomDir;
};

struct LEDU {
    float2 res;
    float ledsAcross; float rows;
    int round; float gap; float bloom; float boost;
};

struct PresentU {
    float4 dst; float4 src;
    int rotation; int pad0; int pad1; int pad2;
};

struct StageU { float4 m; float2 t; float2 pad; };
struct PatternU {
    float4 m; float4 tile; float4 plate;
    float2 t; float2 res; float2 half_;
    float cell; float gain;
    int columns; int rows; int quarter; int shared; int magenta; int pad0;
};
struct OutlineU { float4 dst; int count; int pad0; int pad1; int pad2; };
struct RegionInv { float4 a; float4 b; float4 color; };
struct SurfaceU {
    float4 r0; float4 r1; float4 r2;
    float4 crop; float4 blend;
    float2 proportions; float2 size;
    float curve; float gamma; float black; int maskCount;
    int helper; int magenta; int columns; int rows;
};
struct MaskU { int start; int count; int mode; float softness; };
struct AidV { float4 position; float4 color; };

struct VOut {
    float4 position [[position]];
    float2 uv;          // 0...1, top-left origin
};

constexpr sampler linClamp(filter::linear, address::clamp_to_edge);
constexpr sampler linMirror(filter::linear, address::mirrored_repeat);
constexpr sampler mipClamp(filter::linear, mip_filter::linear, address::clamp_to_edge);

// One oversized triangle covering the viewport.
vertex VOut fullscreen_vertex(uint vid [[vertex_id]]) {
    float2 p = float2(float((vid << 1) & 2), float(vid & 2));
    VOut o;
    o.position = float4(p * 2.0 - 1.0, 0.0, 1.0);
    o.uv = float2(p.x, 1.0 - p.y);
    return o;
}

// ---------------------------------------------------------------- helpers
#define PI 3.14159265
#define TAU 6.28318531

static inline float ss(float a, float b, float x) {
    // smoothstep that also works with a > b (MSL leaves that undefined).
    float t = saturate((x - a) / (b - a));
    return t * t * (3.0 - 2.0 * t);
}

static inline float max3(float3 c) { return max(c.x, max(c.y, c.z)); }

static inline float easeOutCubic(float x) {
    float y = 1.0 - saturate(x);
    return 1.0 - y * y * y;
}

static inline float3 hsv2rgb(float3 c) {
    float3 p = abs(fract(c.xxx + float3(1.0, 2.0 / 3.0, 1.0 / 3.0)) * 6.0 - 3.0);
    return c.z * mix(float3(1.0), saturate(p - 1.0), c.y);
}

static inline float3 hue3(float h) { return hsv2rgb(float3(fract(h), 1.0, 1.0)); }
static inline float3 hueS(float h, float s) { return hsv2rgb(float3(fract(h), s, 1.0)); }

static inline float hash11(float p) {
    p = fract(p * 0.1031);
    p *= p + 33.33;
    p *= p + p;
    return fract(p);
}

static inline float hash21(float2 p) {
    float3 p3 = fract(float3(p.xyx) * 0.1031);
    p3 += dot(p3, p3.yzx + 33.33);
    return fract((p3.x + p3.y) * p3.z);
}

static inline float2 hash22(float2 p) { return float2(hash21(p), hash21(p + 19.19)); }

static inline float3 desaturate(float3 c, float s) {
    float l = dot(c, float3(0.2126, 0.7152, 0.0722));
    return mix(float3(l), c, saturate(s));
}

static inline float vnoise(float2 p) {
    float2 i = floor(p);
    float2 f = fract(p);
    float2 u = f * f * (3.0 - 2.0 * f);
    float a = hash21(i);
    float b = hash21(i + float2(1.0, 0.0));
    float c = hash21(i + float2(0.0, 1.0));
    float d = hash21(i + float2(1.0, 1.0));
    return mix(mix(a, b, u.x), mix(c, d, u.x), u.y);
}

static inline float fbm3(float2 p) {
    float v = 0.0;
    float a = 0.5;
    for (int i = 0; i < 3; i++) {
        v += a * vnoise(p);
        p = float2(p.x * 1.6 + p.y * 1.2, -p.x * 1.2 + p.y * 1.6) + float2(17.1, 9.3);
        a *= 0.5;
    }
    return v * 1.14;
}

static inline float fbm(float2 p) {
    float v = 0.0;
    float a = 0.5;
    for (int i = 0; i < 5; i++) {
        v += a * vnoise(p);
        p = float2(p.x * 1.6 + p.y * 1.2, -p.x * 1.2 + p.y * 1.6) + float2(17.1, 9.3);
        a *= 0.5;
    }
    return v;
}

// Aspect-correct coordinates: origin at the centre, y up, unit = min(width, height).
static inline float2 aspectP(float2 px, float2 res) {
    float m = min(res.x, res.y);
    float2 p = (px - 0.5 * res) / m;
    return float2(p.x, -p.y);
}

// Half extents of the screen in aspectP units (e.g. (0.889, 0.5) for 16:9).
static inline float2 halfExt(float2 res) { return 0.5 * res / min(res.x, res.y); }

static inline float specAt(texture2d<float> s, float x) {
    return s.sample(linClamp, float2(saturate(x), 0.5)).r;
}

// Inverse of a clockwise rotation by r * 90 degrees, in normalized uv space.
static inline float2 rotInv(float2 uv, int r) {
    switch (r) {
        case 1: return float2(uv.y, 1.0 - uv.x);
        case 2: return float2(1.0 - uv.x, 1.0 - uv.y);
        case 3: return float2(1.0 - uv.y, uv.x);
        default: return uv;
    }
}

static inline float3 hueRotate(float3 c, float a) {
    const float3 k = float3(0.57735027);
    float ca = cos(a);
    return c * ca + cross(k, c) * sin(a) + k * dot(k, c) * (1.0 - ca);
}

// Generators return premultiplied colour + coverage alpha.
static inline float4 opaqueC(float3 c) { return float4(max(c, 0.0), 1.0); }
static inline float4 coverage(float3 c) {
    c = max(c, 0.0);
    return float4(c, saturate(max3(c) * 1.25));
}

// ---------------------------------------------------------------- light palettes
constant float3 kPalettes[24] = {
    float3(1.00, 0.05, 0.02), float3(1.00, 0.55, 0.05), float3(1.00, 0.85, 0.60),   // red / amber / warm
    float3(0.05, 0.20, 1.00), float3(0.00, 0.90, 1.00), float3(0.95, 0.10, 1.00),   // blue / cyan / magenta
    float3(1.00, 0.05, 0.60), float3(0.55, 0.05, 1.00), float3(1.00, 0.45, 0.80),   // pink / purple
    float3(0.10, 1.00, 0.20), float3(0.00, 1.00, 0.80), float3(0.70, 1.00, 0.05),   // green / aqua / lime
    float3(1.00, 0.35, 0.00), float3(1.00, 0.02, 0.10), float3(1.00, 0.85, 0.05),   // orange / red / yellow
    float3(0.40, 0.05, 1.00), float3(0.10, 0.30, 1.00), float3(0.90, 0.85, 1.00),   // UV / blue / cold white
    float3(0.00, 0.85, 1.00), float3(0.85, 0.95, 1.00), float3(0.05, 0.25, 1.00),   // ice
    float3(1.00, 0.20, 0.45), float3(1.00, 0.55, 0.10), float3(1.00, 0.80, 0.25),   // sunset
};

static inline int paletteIndex(constant GenU& u, int barShift) {
    int pb = max(u.paletteBars, 1);
    int k = (u.barCount + barShift) / pb + int(u.seed * 8.0);
    return ((k % 8) + 8) % 8;
}

static inline float3 paletteColor(int pal, int slot) { return kPalettes[pal * 3 + (slot % 3)]; }

static inline float3 lightColor(constant GenU& u, int slot) {
    if (u.paletteBars <= 0) { return (slot & 1) == 0 ? hue3(u.hue1) : hue3(u.hue2); }
    return paletteColor(paletteIndex(u, 0), slot);
}

// ---------------------------------------------------------------- layer blending
// dst: the accumulated image (programmable blending, read from the attachment).
// src: premultiplied colour, a = coverage.
static inline float4 blendLayer(float4 dst, float4 src, float opacity, int mode) {
    float a = saturate(src.a) * opacity;
    float3 S = src.a > 1e-4 ? src.rgb / src.a : float3(0.0);
    float3 P = src.rgb * opacity;
    float3 D = dst.rgb;
    float3 r;
    switch (mode) {
        case 1: r = D + P; break;                                   // add
        case 2: r = 1.0 - (1.0 - D) * (1.0 - saturate(P)); break;   // screen
        case 3: r = mix(D, D * S, a); break;                        // multiply
        case 4: r = mix(D, abs(D - S), a); break;                   // difference
        case 5: r = mix(D, max(D, S), a); break;                    // lighten
        default: r = D * (1.0 - a) + P; break;                      // normal
    }
    return float4(saturate(r), 1.0);
}
"""#
}
