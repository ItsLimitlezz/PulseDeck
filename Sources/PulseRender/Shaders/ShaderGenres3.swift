// Techno toolkit, batch 2: monochrome, beat-quantised generators
// (box tunnel, moiré, barcode, op-art waves, cross grid).
// Every generator returns premultiplied colour + coverage alpha like the rest.

extension ShaderSource {
    static let genres3 = #"""
// ---------------------------------------------------------------- shared helpers (techno 2)
static inline float t2_box(float2 p, float2 b) {
    float2 d = abs(p) - b;
    return length(max(d, 0.0)) + min(max(d.x, d.y), 0.0);
}

static inline float2 t2_rot(float2 p, float a) {
    float c = cos(a), s = sin(a);
    return float2(c * p.x - s * p.y, s * p.x + c * p.y);
}

/// Anti-aliased "inside" for a signed distance in aspect units.
static inline float t2_fill(float d, float pxw) { return 1.0 - ss(-pxw, pxw, d); }

// ---------------------------------------------------------------- Techno: box tunnel
// Nested squares rush outward, one new square per beat (lurching on the beat),
// the whole tunnel turns 22.5° per bar and twists with depth.
static float4 gen_boxTunnel(float2 px, constant GenU& u, texture2d<float> spec) {
    float2 p = aspectP(px, u.res);
    float pxw = 1.0 / min(u.res.x, u.res.y);
    float barTurn = float(u.barCount % 16) + easeOutCubic(saturate(u.barPhase * 4.0));
    float twist = 0.25 * sin(u.time * 0.21);
    float r0 = max(abs(p.x), abs(p.y));
    float a = barTurn * PI / 8.0 + twist * log(max(r0, 1e-3));
    float2 q = t2_rot(p, a);
    float d = max(abs(q.x), abs(q.y));                            // square "radius"
    float lurch = float(u.beatCount % 4096) + easeOutCubic(saturate(u.phase * 2.2));
    float K = 2.1;                                                // squares per unit of log-radius
    float v = log(max(d, 1e-4)) * K - lurch;
    float fw = max(fwidth(v), 1e-4);
    float w = (0.045 + 0.09 * u.kick * exp(-u.phase * 4.0)) * (1.0 + 0.6 * u.bass);
    float distToLine = (0.5 - abs(fract(v) - 0.5));               // in ring units
    float line = 1.0 - ss(w - fw, w + fw, distToLine);
    // Every 4th bar the bands fill in alternately (checker tunnel).
    float fillBand = (u.barCount % 4 == 3) ? step(0.5, fract(v * 0.5)) * 0.85 : 0.0;
    float depthFade = ss(0.015, 0.09, d);                         // centre would alias
    float col = max(line, fillBand) * depthFade;
    // A thin hot core flash on each beat.
    col += exp(-d * 60.0) * exp(-u.phase * 6.0) * 0.8;
    float3 c = mix(float3(1.0), hue3(u.hue1), 0.08) * col;
    return coverage(c * u.intensity);
}

// ---------------------------------------------------------------- Techno: moiré
// Two sets of concentric rings interfere; the centres drift, the kick pushes
// them apart and the ring frequency jumps every bar. Hard black & white.
static float4 gen_moire(float2 px, constant GenU& u, texture2d<float> spec) {
    float2 p = aspectP(px, u.res);
    float t = u.time;
    float kickPush = 0.04 * u.kick * exp(-u.phase * 3.0);
    float sep = 0.07 + 0.05 * sin(t * 0.23) + kickPush;
    float2 drift = float2(sin(t * 0.17), cos(t * 0.13)) * 0.08;
    float2 c1 = drift + float2(-sep, 0.3 * sep * sin(t * 0.31));
    float2 c2 = -drift * 0.5 + float2(sep, -0.3 * sep * sin(t * 0.29));
    float bs = float(u.barCount % 4096);
    float F = 95.0 + 55.0 * floor(hash11(bs * 1.73 + u.seed) * 3.0) / 2.0;   // 95 / 122 / 150
    float v1 = sin(length(p - c1) * F - t * 1.3);
    float v2 = sin(length(p - c2) * F + t * 0.9);
    // Every other bar: rings × straight lines instead of rings × rings.
    if (u.barCount % 2 == 1) {
        float ang = 0.3 * sin(t * 0.11) + float(u.beatCount % 8) * 0.06;
        v2 = sin(t2_rot(p, ang).x * F * 0.9 + t * 0.7);
    }
    float v = v1 * v2;
    float aa = max(fwidth(v), 1e-3);
    float col = ss(-aa, aa, v);
    col *= 0.9 + 0.1 * u.kick;
    float3 c = mix(float3(1.0), hue3(u.hue1), 0.08) * col;
    return opaqueC(c * u.intensity);
}

// ---------------------------------------------------------------- Techno: barcode
// Rows of random-width vertical stripes that step on 16th notes in opposite
// directions; the row under the beat inverts on the hit, the row count changes per bar.
static float4 gen_barcode(float2 px, constant GenU& u, texture2d<float> spec) {
    float2 uv = px / u.res;
    float bs = float(u.barCount % 4096);
    int nr = 1 + int(floor(hash11(bs * 2.17 + u.seed) * 5.0));    // 1…5 rows
    float fr = float(nr);
    float ry = uv.y * fr;
    float row = floor(ry);
    float inRow = fract(ry);
    float gapPx = 6.0 / u.res.y * fr;                               // black gutter between rows
    float gutter = (nr > 1) ? ss(0.0, gapPx, inRow) * (1.0 - ss(1.0 - gapPx, 1.0, inRow)) : 1.0;
    float dir = fmod(row, 2.0) < 0.5 ? 1.0 : -1.0;
    float sixteenth = floor(u.beat * 4.0);
    float stepX = 0.021 * (1.0 + hash11(row * 3.1 + bs));
    float offs = dir * (sixteenth * stepX + easeOutCubic(fract(u.beat * 4.0) * 2.0) * stepX) + hash11(row * 7.7) * 10.0;
    float aspect = u.res.x / u.res.y;
    float x = (uv.x * aspect + offs) * 38.0;
    float cell = floor(x);
    float f = fract(x);
    float duty = 0.15 + 0.7 * hash11(cell * 1.31 + row * 17.0);
    float on = step(0.28, hash11(cell * 4.7 + row * 5.3));
    float aa = 38.0 * aspect / u.res.x * 1.2;
    float stripe = on * ss(0.0, aa, f) * (1.0 - ss(duty - aa, duty + aa, f));
    // Wide "guard" bars every 13 cells so it reads as a barcode.
    stripe = max(stripe, step(fmod(cell, 13.0), 0.5) * (1.0 - ss(0.4 - aa, 0.4 + aa, f)));
    // The row the beat lands on flips to negative for the first part of the beat.
    int hitRow = u.beatCount % nr;
    if (int(row) == hitRow && u.phase < 0.35 + 0.3 * u.kick) { stripe = 1.0 - stripe; }
    float3 c = mix(float3(1.0), hue3(u.hue1), 0.08) * stripe * gutter;
    return opaqueC(c * u.intensity);
}

// ---------------------------------------------------------------- Techno: op-art waves
// Horizontal black/white bands bent by travelling bulges (op-art), the bulge
// height kicks on every beat and a new bulge launches each bar.
static float4 gen_opWaves(float2 px, constant GenU& u, texture2d<float> spec) {
    float2 p = aspectP(px, u.res);
    float2 he = halfExt(u.res);
    float t = u.time;
    float amp = 0.05 + 0.07 * u.kick * exp(-u.phase * 3.0) + 0.03 * u.bass;
    float disp = 0.0;
    for (int i = 0; i < 3; i++) {
        float fi = float(i);
        float bk = float((u.barCount - i) % 4096);
        // Each bulge travels across the screen over 3 bars.
        float prog = (fi + u.barPhase) / 3.0;
        float side = hash11(bk * 1.9) > 0.5 ? 1.0 : -1.0;
        float cx = side * mix(-he.x - 0.3, he.x + 0.3, prog);
        float cy = (hash11(bk * 4.3) - 0.5) * he.y * 1.4;
        float2 d = p - float2(cx, cy);
        float g = exp(-dot(d, d) / (0.06 + 0.04 * hash11(bk * 2.2)));
        disp += g * (hash11(bk * 6.1) > 0.5 ? 1.0 : -1.0);
    }
    disp += 0.25 * sin(p.x * 3.0 + t * 0.6) * sin(p.y * 2.0 - t * 0.4);
    float N = 26.0;
    float v = (p.y + disp * amp * 3.0) * N;
    // Band width breathes with the displacement (thicker where the bulge rises).
    float duty = 0.5 + 0.32 * tanh(disp * 1.5);
    float f = fract(v);
    float aa = max(fwidth(v), 1e-3);
    float band = ss(0.0, aa, f) * (1.0 - ss(duty - aa, duty + aa, f));
    float3 c = mix(float3(1.0), hue3(u.hue1), 0.08) * band;
    return opaqueC(c * u.intensity);
}

// ---------------------------------------------------------------- Techno: cross grid
// A grid of plus signs that turn 45° on every beat (+ ↔ ×) in a wave from the
// centre; on the downbeat a random scatter of cells fills solid.
static float4 gen_crossGrid(float2 px, constant GenU& u, texture2d<float> spec) {
    float2 p = aspectP(px, u.res);
    float pxw = 1.0 / min(u.res.x, u.res.y);
    float cellS = 0.125;
    float2 cid = floor(p / cellS + 0.5);
    float2 q = p - cid * cellS;
    float dist = length(cid) * 0.08;
    float turn = float(u.beatCount % 4096) + easeOutCubic(saturate(u.phase * 3.0 - dist));
    float a = turn * PI / 4.0;
    q = t2_rot(q, a);
    float pulse = 1.0 + 0.25 * u.kick * exp(-u.phase * 4.0);
    float L = 0.045 * pulse, W = 0.0075 * pulse;
    float d = min(t2_box(q, float2(L, W)), t2_box(q, float2(W, L)));
    float col = t2_fill(d, pxw);
    // Downbeat scatter: ~18% of the cells become solid squares for the first beat of the bar.
    float bs = float(u.barCount % 4096);
    float pick = hash21(cid + bs * 3.7);
    if (u.beatCount % 4 == 0 && pick < 0.18) {
        float sq = t2_fill(t2_box(q, float2(cellS * 0.36)), pxw) * exp(-u.phase * 2.5);
        col = max(col, sq);
    }
    // Faint ghost of the grid lines.
    float2 g = abs(fract(p / cellS + 0.5) - 0.5) * cellS;
    col = max(col, (1.0 - ss(0.0, pxw * 1.2, min(g.x, g.y))) * 0.08);
    float3 c = mix(float3(1.0), hue3(u.hue1), 0.08) * col;
    return coverage(c * u.intensity);
}
"""#
}
