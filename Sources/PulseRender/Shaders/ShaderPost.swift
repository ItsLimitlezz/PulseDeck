// Fragment entry points: generator/media layers (programmable blending onto
// the composite), the master FX pass (+ feedback MRT), the LED-wall look and
// the present pass (rotation, wall tile crop, preview letterbox).

extension ShaderSource {
    static let post = #"""
// ---------------------------------------------------------------- layer entry points
#define GEN_ENTRY(NAME) \
fragment float4 NAME##_frag(VOut in [[stage_in]], float4 dst [[color(0)]], \
                            constant GenU& u [[buffer(0)]], texture2d<float> spec [[texture(0)]]) { \
    float4 c = gen_##NAME(in.position.xy, u, spec); \
    c.rgb = desaturate(c.rgb, u.saturation); \
    return blendLayer(dst, c, u.opacity, u.blend); \
}

GEN_ENTRY(tunnel)
GEN_ENTRY(lasers)
GEN_ENTRY(plasma)
GEN_ENTRY(strobeGrid)
GEN_ENTRY(beatRings)
GEN_ENTRY(warpStars)
GEN_ENTRY(spectrum)
GEN_ENTRY(scanlines)
GEN_ENTRY(colorFlash)
GEN_ENTRY(lightWash)
GEN_ENTRY(lightStrobe)
GEN_ENTRY(lightChase)
GEN_ENTRY(lightSweep)
GEN_ENTRY(lightBlinder)
GEN_ENTRY(smoke)
GEN_ENTRY(minimalPulse)
GEN_ENTRY(wobble)
GEN_ENTRY(glitchBlocks)
GEN_ENTRY(hexGrid)
GEN_ENTRY(voronoi)
GEN_ENTRY(oscilloscope)
GEN_ENTRY(synthGrid)
GEN_ENTRY(particles)
GEN_ENTRY(fractal)
GEN_ENTRY(prism)
GEN_ENTRY(aurora)
GEN_ENTRY(metaballs)
GEN_ENTRY(lightning)
GEN_ENTRY(terrain)
GEN_ENTRY(digitalRain)
GEN_ENTRY(sunburst)
GEN_ENTRY(liquidMetal)
GEN_ENTRY(ink)
GEN_ENTRY(dotMatrix)
GEN_ENTRY(wireframe)
GEN_ENTRY(slashBars)
GEN_ENTRY(scribbleSphere)
GEN_ENTRY(boxTunnel)
GEN_ENTRY(moire)
GEN_ENTRY(barcode)
GEN_ENTRY(opWaves)
GEN_ENTRY(crossGrid)

fragment float4 media_frag(VOut in [[stage_in]], float4 dst [[color(0)]],
                           constant MediaU& u [[buffer(0)]], texture2d<float> src [[texture(0)]]) {
    float2 suv = (in.uv - 0.5) * u.uvScale + u.uvCenter;
    if (any(suv < 0.0) || any(suv > 1.0)) { return dst; }
    float4 c = src.sample(mipClamp, rotInv(suv, u.srcRot));
    return blendLayer(dst, c, u.opacity, u.blend);
}

// ---------------------------------------------------------------- master FX
struct FXOut {
    float4 color [[color(0)]];
    float4 feedback [[color(1)]];
};

static inline float luma(float3 c) { return dot(c, float3(0.2126, 0.7152, 0.0722)); }

static inline float2 rot2(float2 p, float a) {
    float c = cos(a), s = sin(a);
    return float2(c * p.x - s * p.y, s * p.x + c * p.y);
}

// Order: geometry (shake, tile, mirror, kaleido, fisheye, swirl, ripple, zoom,
// glitch, pixelate) → sampling (RGB split, radial blur, pixel-sort melt, VHS
// chroma bleed, edge glow) → feedback (trails) → colour ops (bloom, hue,
// invert, posterize, duotone, halftone, desaturate, contrast, grain/VHS noise,
// pump, vignette, brightness, strobe/flash, blackout).
fragment FXOut fx_frag(VOut in [[stage_in]], constant FXU& u [[buffer(0)]],
                       texture2d<float> comp [[texture(0)]], texture2d<float> prev [[texture(1)]],
                       texture2d<float> bloomTex [[texture(2)]]) {
    float m = min(u.res.x, u.res.y);
    float2 uv = in.uv;
    // Shake (deterministic per beat, computed on the CPU)
    if (u.shakeRot != 0.0 || any(u.shakeOff != 0.0)) {
        float2 q = (uv - 0.5) * u.res / m;
        q = rot2(q, u.shakeRot) + u.shakeOff;
        uv = q * m / u.res + 0.5;
    }
    // Tile N×N, alternate cells mirrored
    if (u.tile >= 2) {
        float2 g = uv * float(u.tile);
        float2 cell = floor(g);
        float2 f = fract(g);
        if (fmod(cell.x, 2.0) >= 1.0) { f.x = 1.0 - f.x; }
        if (fmod(cell.y, 2.0) >= 1.0) { f.y = 1.0 - f.y; }
        uv = f;
    }
    // VHS tracking wobble + roll band
    if (u.vhs > 0.001) {
        uv.x += sin(uv.y * 28.0 + u.time * 2.3) * 0.0012 * u.vhs;
        float roll = fract(u.time * 0.07);
        float band = exp(-abs(uv.y - roll) * 90.0);
        uv.x += band * 0.012 * u.vhs * (hash11(floor(uv.y * 240.0) + floor(u.time * 30.0)) - 0.3);
    }
    // Mirror
    if (u.mirror == 1 || u.mirror == 3) { uv.x = uv.x > 0.5 ? 1.0 - uv.x : uv.x; }
    if (u.mirror == 2 || u.mirror == 3) { uv.y = uv.y > 0.5 ? 1.0 - uv.y : uv.y; }
    float2 p = (uv - 0.5) * u.res / m;
    // Kaleidoscope
    if (u.kaleido >= 2) {
        float seg = TAU / float(u.kaleido);
        float r = length(p);
        float a = atan2(p.y, p.x) + u.kaleidoRot;
        a = fmod(a + TAU * 8.0, seg);
        a = abs(a - seg * 0.5);
        p = r * float2(cos(a), sin(a));
    }
    // Fisheye (+) / pinch (−)
    if (u.fisheye != 0.0) {
        p *= 1.0 + u.fisheye * (dot(p, p) - 0.25) * 0.9;
    }
    // Swirl
    if (u.swirl != 0.0) {
        float r = length(p);
        p = rot2(p, u.swirl * exp(-r * 2.2));
    }
    // Ripple rings from the centre (current + previous beat)
    if (u.ripple > 0.0) {
        float r = length(p) + 1e-4;
        float w = 0.0;
        for (int k = 0; k < 2; k++) {
            float age = u.rippleAge + float(k);
            float front = age * 0.55;
            w += sin((r - front) * 46.0) * exp(-abs(r - front) * 9.0) * exp(-age * 1.4);
        }
        p += (p / r) * w * 0.03 * u.ripple;
    }
    // Beat zoom
    p /= u.zoom;
    uv = p * m / u.res + 0.5;
    // Beat glitch slices
    float glitchShift = 0.0;
    if (u.glitch > 0.001) {
        float rows = 6.0 + floor(hash11(u.glitchSeed * 1.31) * 18.0);
        float row = floor(uv.y * rows);
        float hr = hash11(row * 7.13 + u.glitchSeed * 31.7);
        if (hr < u.glitch * 0.7) {
            glitchShift = (hash11(row * 3.1 + u.glitchSeed) - 0.5) * 0.3 * u.glitch;
            uv.x += glitchShift;
        }
    }
    // Pixelate
    if (u.pixelSize > 1.0) {
        float2 b = float2(u.pixelSize) / u.res;
        uv = (floor(uv / b) + 0.5) * b;
    }
    // RGB split (radial, kick-reactive)
    float2 dir = uv - 0.5;
    float2 off = dir * u.rgbSplit * 2.0 + float2(glitchShift * 0.15, 0.0);
    float3 c;
    c.r = comp.sample(linMirror, uv + off).r;
    c.g = comp.sample(linMirror, uv).g;
    c.b = comp.sample(linMirror, uv - off).b;
    // Radial (zoom) blur
    if (u.radialBlur > 0.0) {
        float3 acc = c;
        for (int k = 1; k <= 9; k++) {
            float2 suv = mix(uv, float2(0.5), float(k) / 9.0 * u.radialBlur);
            acc += comp.sample(linMirror, suv).rgb;
        }
        c = mix(c, acc / 10.0, 0.85);
    }
    // Pixel-sort melt: bright pixels above smear down into streaks
    if (u.pixelSort > 0.0) {
        float3 best = float3(0.0);
        float colRand = 0.6 + 0.8 * hash11(floor(uv.x * u.res.x / 3.0));
        for (int k = 1; k <= 12; k++) {
            float2 suv = uv - float2(0.0, float(k) * u.sortStep * colRand);
            float3 sc = comp.sample(linClamp, suv).rgb;
            float w = ss(0.3, 0.7, luma(sc)) * (1.0 - float(k) / 16.0);
            best = max(best, sc * w);
        }
        c = max(c, best * u.pixelSort);
    }
    // VHS chroma bleed (luma sharp, chroma smeared to the right)
    if (u.vhs > 0.001) {
        float2 o = float2(3.0 / u.res.x, 0.0) * (1.0 + 2.0 * u.vhs);
        float3 cb = (comp.sample(linMirror, uv - o).rgb + comp.sample(linMirror, uv - 2.0 * o).rgb
                   + comp.sample(linMirror, uv - 3.0 * o).rgb) / 3.0;
        float l = luma(c);
        float3 chroma = cb - luma(cb);
        c = mix(c, saturate(l + chroma * 1.25), u.vhs);
    }
    // Edge glow (Sobel on luma, coloured by the image itself)
    if (u.edgeGlow > 0.0) {
        float2 t = 1.5 / u.res;
        float tl = luma(comp.sample(linMirror, uv + float2(-t.x, -t.y)).rgb);
        float tc = luma(comp.sample(linMirror, uv + float2(0.0, -t.y)).rgb);
        float tr = luma(comp.sample(linMirror, uv + float2(t.x, -t.y)).rgb);
        float ml = luma(comp.sample(linMirror, uv + float2(-t.x, 0.0)).rgb);
        float mr = luma(comp.sample(linMirror, uv + float2(t.x, 0.0)).rgb);
        float bl = luma(comp.sample(linMirror, uv + float2(-t.x, t.y)).rgb);
        float bc = luma(comp.sample(linMirror, uv + float2(0.0, t.y)).rgb);
        float br = luma(comp.sample(linMirror, uv + float2(t.x, t.y)).rgb);
        float gx = (tr + 2.0 * mr + br) - (tl + 2.0 * ml + bl);
        float gy = (bl + 2.0 * bc + br) - (tl + 2.0 * tc + tr);
        float e = saturate(length(float2(gx, gy)) * 2.5);
        float3 ec = c / max(max3(c), 0.08);              // the image's own hue, full brightness
        ec = mix(ec, float3(1.0), 0.15);
        c = c * (1.0 - 0.45 * u.edgeGlow) + ec * e * u.edgeGlow * 1.6;
    }
    // Trails / feedback (stored before colour ops so strobes never smear)
    float2 fuv = (in.uv - 0.5) * 0.985 + 0.5;
    float3 pv = prev.sample(linClamp, fuv).rgb;
    float3 fb = max(c, pv * u.trails);
    FXOut o;
    o.feedback = float4(fb, 1.0);
    // Colour ops
    float3 col = fb;
    if (u.bloom > 0.0) { col += bloomTex.sample(linClamp, uv).rgb * u.bloom * 1.4; }
    col = hueRotate(col, u.hueAngle);
    col = mix(col, 1.0 - saturate(col), u.invert);
    if (u.posterLevels > 1.0) { col = floor(saturate(col) * u.posterLevels + 0.5) / u.posterLevels; }
    if (u.duotone > 0.0) {
        float l = saturate(luma(col));
        float3 h1 = hue3(u.duoHue1) * 0.85, h2 = mix(hue3(u.duoHue2), float3(1.0), 0.3);
        float3 dc = l < 0.5 ? mix(float3(0.0), h1, l * 2.0) : mix(h1, h2, (l - 0.5) * 2.0);
        col = mix(col, dc, u.duotone);
    }
    if (u.halftone > 0.0) {
        float2 hp = rot2(in.uv * u.res, 0.785398) / u.halftoneCell;
        float2 hf = fract(hp) - 0.5;
        float l = saturate(luma(col));
        float radius = sqrt(l) * 0.62 * u.halftoneScale;
        float aa = 1.2 / u.halftoneCell;
        float dotMask = 1.0 - ss(radius - aa, radius + aa, length(hf));
        float3 hc = col / max(max3(col), 0.05) * min(1.0, 0.35 + l);
        col = mix(col, hc * dotMask, u.halftone);
    }
    if (u.desaturate > 0.0) { col = mix(col, float3(luma(col)), u.desaturate); }
    if (u.contrast > 0.0) {
        float k = 1.0 + 5.0 * u.contrast;
        float3 crushed = saturate((col - 0.5) * k + 0.5);
        col = mix(col, crushed, saturate(u.contrast * 1.5));
    }
    if (u.grain > 0.0) {
        float n = hash21(floor(in.position.xy) + float2(fract(u.time * 7.13) * 513.0, fract(u.time * 3.7) * 271.0)) - 0.5;
        col += n * u.grain * (0.18 + 0.12 * (1.0 - luma(col)));
    }
    if (u.vhs > 0.001) {
        float line = hash11(floor(in.position.y * 0.5) + floor(u.time * 60.0) * 0.37) - 0.5;
        col += line * 0.05 * u.vhs;
        float roll = fract(u.time * 0.07);
        col += exp(-abs(in.uv.y - roll) * 160.0) * 0.18 * u.vhs;
        col *= 1.0 - 0.12 * u.vhs * (0.5 + 0.5 * sin(in.position.y * PI * 0.5));
    }
    col *= u.pump;
    float2 vq = (in.uv - 0.5) * 2.0;
    col *= 1.0 - u.vignette * ss(0.35, 1.45, length(vq));
    col *= u.brightness;
    col = mix(col, float3(1.0), saturate(u.strobe * 0.95 + u.flash));
    col *= 1.0 - u.blackout;
    o.color = float4(saturate(col), 1.0);
    return o;
}

// Bloom: bright-pass + 4-tap downsample into a quarter-resolution texture...
fragment float4 bloom_down_frag(VOut in [[stage_in]], constant FXU& u [[buffer(0)]],
                                texture2d<float> src [[texture(0)]]) {
    float2 t = 1.0 / float2(src.get_width(), src.get_height());
    float3 c = src.sample(linClamp, in.uv + float2(-t.x, -t.y)).rgb + src.sample(linClamp, in.uv + float2(t.x, -t.y)).rgb
             + src.sample(linClamp, in.uv + float2(-t.x, t.y)).rgb + src.sample(linClamp, in.uv + float2(t.x, t.y)).rgb;
    c *= 0.25;
    float l = luma(c);
    return float4(c * ss(0.45, 0.9, l), 1.0);
}

// ...then a separable 9-tap blur (direction in u.bloomDir, in texels).
fragment float4 bloom_blur_frag(VOut in [[stage_in]], constant FXU& u [[buffer(0)]],
                                texture2d<float> src [[texture(0)]]) {
    float2 t = u.bloomDir / float2(src.get_width(), src.get_height());
    const float w[5] = { 0.227, 0.195, 0.122, 0.054, 0.016 };
    float3 c = src.sample(linClamp, in.uv).rgb * w[0];
    for (int i = 1; i < 5; i++) {
        c += src.sample(linClamp, in.uv + t * float(i) * 1.5).rgb * w[i];
        c += src.sample(linClamp, in.uv - t * float(i) * 1.5).rgb * w[i];
    }
    return float4(c, 1.0);
}

// ---------------------------------------------------------------- LED wall look
static inline float3 ledCell(texture2d<float> src, float2 cell, float2 pitch, float2 res) {
    float2 c = (cell + 0.5) * pitch;
    float2 q = pitch * 0.25;
    float3 s = src.sample(linClamp, (c + float2(-q.x, -q.y)) / res).rgb
             + src.sample(linClamp, (c + float2( q.x, -q.y)) / res).rgb
             + src.sample(linClamp, (c + float2(-q.x,  q.y)) / res).rgb
             + src.sample(linClamp, (c + float2( q.x,  q.y)) / res).rgb;
    return s * 0.25;
}

fragment float4 led_frag(VOut in [[stage_in]], constant LEDU& u [[buffer(0)]],
                         texture2d<float> src [[texture(0)]]) {
    float2 px = in.uv * u.res;
    float2 pitch = float2(u.res.x / u.ledsAcross, u.res.y / u.rows);
    float2 grid = px / pitch;
    float2 cell = floor(grid);
    float2 f = fract(grid) - 0.5;
    float3 c = ledCell(src, cell, pitch, u.res);
    float radius = 0.5 * (1.0 - u.gap);
    float d = u.round != 0 ? length(f) : max(abs(f.x), abs(f.y));
    float aa = 1.0 / min(pitch.x, pitch.y);
    float dotMask = 1.0 - ss(radius - aa, radius + aa, d);
    float3 led = c * dotMask * (0.8 + 0.3 * (1.0 - saturate(d / max(radius, 1e-3))));
    float3 glow = float3(0.0);
    if (u.bloom > 0.001) {
        for (int dy = -1; dy <= 1; dy++) {
            for (int dx = -1; dx <= 1; dx++) {
                float2 nc = cell + float2(dx, dy);
                float2 delta = grid - (nc + 0.5);
                float w = exp(-dot(delta, delta) * 2.2);
                glow += src.sample(linClamp, (nc + 0.5) * pitch / u.res).rgb * w;
            }
        }
    }
    float3 col = (led + glow * u.bloom * 0.3) * u.boost;
    return float4(saturate(col), 1.0);
}

// ---------------------------------------------------------------- present
fragment float4 present_frag(VOut in [[stage_in]], constant PresentU& u [[buffer(0)]],
                             texture2d<float> src [[texture(0)]]) {
    float2 uv = (in.uv - u.dst.xy) / u.dst.zw;
    if (any(uv < 0.0) || any(uv > 1.0)) { return float4(0.0, 0.0, 0.0, 1.0); }
    uv = rotInv(uv, u.rotation);
    uv = u.src.xy + uv * u.src.zw;
    return float4(src.sample(linClamp, uv).rgb, 1.0);
}

// ---------------------------------------------------------------- stage mapping
// A mapped screen shows its (possibly rotated) patch of the stage canvas.
fragment float4 stage_sample_frag(VOut in [[stage_in]], constant StageU& u [[buffer(0)]],
                                  texture2d<float> src [[texture(0)]]) {
    float2 s = float2(u.m.x * in.uv.x + u.m.z * in.uv.y + u.t.x,
                      u.m.y * in.uv.x + u.m.w * in.uv.y + u.t.y);
    if (any(s < 0.0) || any(s > 1.0)) { return float4(0.0, 0.0, 0.0, 1.0); }
    return float4(src.sample(linClamp, s).rgb, 1.0);
}

// ---------------------------------------------------------------- identification test pattern
// Static by design: no time, beat or audio input.
static inline float patLine(float distPx, float width) { return saturate(width * 0.5 - distPx + 0.5); }

fragment float4 test_pattern_frag(VOut in [[stage_in]], constant PatternU& u [[buffer(0)]],
                                  texture2d_array<float> labels [[texture(0)]]) {
    const float3 ground = float3(11.0, 12.0, 14.0) / 255.0;
    const float3 cyan = float3(57.0, 231.0, 255.0) / 255.0, magenta = float3(255.0, 0.0, 184.0) / 255.0;
    float3 lead = u.magenta != 0 ? magenta : cyan, other = u.magenta != 0 ? cyan : magenta;

    // Which tile, and where in it (d = pixels from its middle). The strips behind the bezels stay black.
    float2 px = in.uv * u.res, size = u.tile.zw;
    float2 idx = clamp(floor(px / max(u.tile.xy, float2(1.0))), float2(0.0), float2(u.columns - 1, u.rows - 1));
    float2 origin = idx * u.tile.xy, d = px - origin - size * 0.5;
    if (any(abs(d) > size * 0.5 + 0.01)) { return float4(0.0, 0.0, 0.0, 1.0); }
    float m = min(size.x, size.y), w = max(1.0, m / 720.0);          // line unit in pixels

    // Grid space (continuous across screens and tiles); `per` = grid units per pixel along x and y.
    float2 g = float2(u.m.x * in.uv.x + u.m.z * in.uv.y, u.m.y * in.uv.x + u.m.w * in.uv.y) + u.t;
    float2 per = max(float2(length(float2(u.m.x / u.res.x, u.m.z / u.res.y)), length(float2(u.m.y / u.res.x, u.m.w / u.res.y))), float2(1e-6));
    float3 c = ground;
    if (all(abs(g) <= u.half_ + per)) {
        float2 k = g / u.cell;
        float2 minor = abs(k - round(k)) * u.cell / per;
        float2 major = abs(k / 4.0 - round(k / 4.0)) * 4.0 * u.cell / per;
        c = mix(c, lead, 0.4 * patLine(min(minor.x, minor.y), w));
        c = mix(c, lead, 0.85 * patLine(min(major.x, major.y), 1.5 * w));
        if (u.shared != 0) {
            float2 h = u.half_;
            float diag = min(abs(g.x * h.y - g.y * h.x), abs(g.x * h.y + g.y * h.x)) / length(h) / sqrt(per.x * per.y);
            c = mix(c, float3(0.95), patLine(diag, 1.5 * w));
        }
    }

    // Circle in grid space: an oval on the wall means a wrong shape somewhere.
    float2 cu = (origin + size * 0.5) / u.res;
    float2 gc = float2(u.m.x * cu.x + u.m.z * cu.y, u.m.y * cu.x + u.m.w * cu.y) + u.t;
    float gw = length(u.m.xy) * size.x / u.res.x, gh = length(u.m.zw) * size.y / u.res.y;
    float r = length(g - gc);
    c = mix(c, other, patLine(abs(r - 0.46 * min(gw, gh)) / sqrt(per.x * per.y), 3.0 * w));

    // Centre cross and border, in screen pixels.
    c = mix(c, other, patLine(min(abs(d.x), abs(d.y)), 2.0 * w));
    float2 e = size * 0.5 - abs(d);
    float edge = min(e.x, e.y);
    c = mix(c, lead, saturate(4.0 * w - edge + 0.5));

    // Upright frame: arrow to the top, filled corner at the top left, label.
    float2 v = d, hv = size * 0.5;
    if (u.quarter == 1) { v = float2(-d.y, d.x); hv = hv.yx; }
    else if (u.quarter == 2) { v = -d; }
    else if (u.quarter == 3) { v = float2(d.y, -d.x); hv = hv.yx; }
    float2 a = float2(v.x, v.y + hv.y - 0.065 * m);                  // from the tip, down
    float head = 0.09 * m;
    bool arrow = (a.y >= 0.0 && a.y <= head && abs(a.x) <= a.y * 0.8) || (a.y > head && a.y <= head * 1.8 && abs(a.x) <= 0.022 * m);
    if (arrow) { c = other; }
    float2 corner = v + hv;
    if (max(corner.x, corner.y) < 0.075 * m) { c = lead; }

    float2 l = (v - u.plate.xy) / u.plate.zw + 0.5;
    if (all(l >= 0.0) && all(l <= 1.0)) {
        c = labels.sample(linClamp, l, uint(idx.y) * uint(u.columns) + uint(idx.x)).rgb;
    }
    return float4(c * u.gain, 1.0);
}

// Preview only: 1-px outlines of every mapped region over the stage canvas.
fragment float4 outline_frag(VOut in [[stage_in]], constant OutlineU& u [[buffer(0)]],
                             constant RegionInv* r [[buffer(1)]]) {
    float2 s = (in.uv - u.dst.xy) / u.dst.zw;
    float3 sh = float3(s, 1.0);
    float4 acc = float4(0.0);
    for (int i = 0; i < u.count; i++) {
        float2 l = float2(dot(r[i].a.xyz, sh), dot(r[i].b.xyz, sh));
        float2 w = max(fwidth(l), float2(1e-6));
        float2 e = min(l, 1.0 - l) / w;               // distance to the edge in pixels
        bool inside = all(l >= 0.0) && all(l <= 1.0);
        if (inside && min(e.x, e.y) < 1.0) { acc = float4(r[i].color.rgb, 1.0); }
    }
    return acc;
}
"""#
}
