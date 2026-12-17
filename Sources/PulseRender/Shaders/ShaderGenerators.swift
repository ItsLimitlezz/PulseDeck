// Visual generators. Each `gen_<kind>` takes the fragment's pixel position,
// the layer uniforms and the 64-bin spectrum texture, and returns premultiplied
// colour + coverage alpha. All of them work in aspect-correct coordinates
// (unit = min(width, height)) so they compose correctly on vertical screens.
// `u.time` is clip-local seconds × params.speed; beat values are beat-exact.

extension ShaderSource {
    static let generators = #"""
// ---------------------------------------------------------------- Tunnel
static float4 gen_tunnel(float2 px, constant GenU& u, texture2d<float> spec) {
    float2 p = aspectP(px, u.res);
    float t = u.time;
    // Drifting vanishing point.
    p -= 0.07 * float2(sin(t * 0.31), cos(t * 0.23));
    float r = max(length(p), 1e-3);
    float a = atan2(p.y, p.x);
    // Beat-locked forward push: one ring per beat, eased.
    float push = float(u.beatCount % 256) + easeOutCubic(u.phase * 2.5);
    float z = 0.55 / r + t * (0.6 + 0.6 * u.buildup) + push;
    float twist = a / TAU + 0.04 * sin(z * 0.35 + t * 0.2) + u.bar * 0.0625;
    const float segs = 16.0;
    float sa = twist * segs;
    float zr = z;
    float2 cellId = floor(float2(sa, zr));
    float2 f = fract(float2(sa, zr));
    float checker = fract((cellId.x + cellId.y) * 0.5) * 2.0;
    float binI = abs(fract(cellId.x / segs) - 0.5) * 2.0;     // symmetric around the tunnel
    float s = specAt(spec, 0.03 + 0.6 * binI);
    float3 c1 = hue3(u.hue1), c2 = hue3(u.hue2);
    // Panels: dark glassy tiles, some lit by the spectrum, shaded along depth.
    float litPanel = step(0.55, hash21(cellId * float2(1.0, 0.37) + float2(0.0, 3.0)));
    float3 panel = mix(c1, c2, checker) * (0.05 + (0.15 + 1.1 * s * s) * litPanel) * (0.35 + 0.65 * f.y);
    // Anti-aliased neon edges; the min() hides the atan2 seam.
    float wx = min(fwidth(sa), fwidth(fract(twist + 0.5) * segs));
    float wz = fwidth(zr);
    float ex = min(f.x, 1.0 - f.x) / max(wx, 1e-4);
    float ez = min(f.y, 1.0 - f.y) / max(wz, 1e-4);
    float ringLine = exp(-ez * 0.5);
    float spokeLine = exp(-ex * 0.7) * 0.35;
    // The ring of the current beat flashes as it passes.
    float beatRing = exp(-u.phase * 4.0) * step(fract((cellId.y - float(u.beatCount % 256)) / 4.0), 0.01);
    float3 lineCol = mix(c1, c2, 0.5 + 0.5 * sin(cellId.y * 0.7)) * 0.9 + 0.25;
    float3 col = panel + lineCol * (ringLine * (0.9 + 1.6 * u.kick + 2.0 * beatRing) + spokeLine);
    float depth = ss(0.0, 0.22, r);                           // far end fades into darkness
    col *= depth;
    col += mix(c2, float3(1.0), 0.35) * exp(-r * 16.0) * (0.3 + 1.2 * u.bass);   // light at the end
    return opaqueC(col * u.intensity);
}

// ---------------------------------------------------------------- Lasers
static float4 gen_lasers(float2 px, constant GenU& u, texture2d<float> spec) {
    float2 p = aspectP(px, u.res);
    float2 ext = halfExt(u.res);
    float3 c1 = hue3(u.hue1), c2 = hue3(u.hue2);
    float haze = 0.45 + 0.55 * fbm3(p * 2.2 + float2(u.time * 0.12, -u.time * 0.05));
    // New fan pattern on every beat, eased in.
    float e = easeOutCubic(u.phase * 3.0);
    float bc = float(u.beatCount);
    float fan = mix(0.35 + hash11(bc - 1.0) * 0.9, 0.35 + hash11(bc) * 0.9, e) * (1.0 - 0.55 * u.buildup);
    float tilt = mix(hash11(bc * 1.7 - 1.7) - 0.5, hash11(bc * 1.7) - 0.5, e) * 0.5;
    float3 col = float3(0.0);
    const int N = 14;
    for (int i = 0; i < N; i++) {
        float side = (i & 1) != 0 ? 1.0 : -1.0;
        float fi = float(i >> 1) / float(N / 2 - 1);
        float2 src = float2(side * ext.x * 0.6, -ext.y - 0.02);
        float sweep = sin(u.time * 0.9 + fi * 2.4 + side * 1.3) * 0.22;
        float ang = 1.5707963 + side * (0.08 + fi * fan) + sweep + tilt;
        float2 dir = float2(cos(ang), sin(ang));
        float2 q = p - src;
        float along = dot(q, dir);
        if (along <= 0.0) { continue; }
        float d = abs(q.x * dir.y - q.y * dir.x);
        if (d > 0.09) { continue; }                    // glow is negligible this far from the beam
        float core = exp(-d * d * 110000.0);
        float glow = exp(-d * 65.0) * 0.22 * haze;
        float gate = hash11(bc * 3.1 + float(i) * 7.7) > 0.3 ? 1.0 : 0.1;
        float fade = exp(-along * 0.32);
        float shimmer = 0.85 + 0.15 * sin(u.gtime * 47.0 + float(i) * 2.1);
        float3 bcol = (i % 4) < 2 ? c1 : c2;
        col += bcol * (core * 1.7 + glow) * fade * gate * shimmer * (0.75 + 0.7 * u.kick);
    }
    for (int s = -1; s <= 1; s += 2) {
        float2 src = float2(float(s) * ext.x * 0.6, -ext.y - 0.02);
        col += mix(c1, c2, 0.5) * exp(-length(p - src) * 22.0) * (0.6 + u.kick);
    }
    col += (c1 + c2) * 0.025 * haze * ss(0.3 - ext.y, -ext.y, p.y);
    return coverage(col * u.intensity);
}

// ---------------------------------------------------------------- Plasma
static float4 gen_plasma(float2 px, constant GenU& u, texture2d<float> spec) {
    float2 p = aspectP(px, u.res) * 1.8;
    float t = u.time * 0.3;
    float2 q = float2(fbm3(p + float2(0.0, t)), fbm3(p + float2(5.2, 1.3) - t * 0.8));
    float2 r = float2(fbm3(p + 3.0 * q + float2(1.7, 9.2) + 0.25 * t + u.bass * 0.5),
                      fbm3(p + 3.0 * q + float2(8.3, 2.8) - 0.2 * t));
    float f = fbm(p + 3.2 * r);
    float s = 0.25 * (sin(p.x * 2.6 + t * 3.0) + sin(p.y * 3.1 - t * 2.3)
                    + sin((p.x + p.y) * 2.2 + t * 1.7) + sin(length(p) * 4.0 - t * 4.0));
    float v = saturate(f * 1.15 + s * 0.15);
    float3 c1 = hue3(u.hue1), c2 = hue3(u.hue2);
    float3 col = mix(c1 * 0.03, c1 * 0.95, ss(0.18, 0.62, v));
    col = mix(col, c2, ss(0.35, 0.95, dot(r, r)) * 0.85);
    col += float3(1.0) * pow(v, 6.0) * (0.35 + 1.3 * u.high);
    float pulse = 0.75 + 0.35 * exp(-u.phase * 4.0) + 0.25 * u.kick;
    return opaqueC(col * pulse * u.intensity);
}

// ---------------------------------------------------------------- Strobe grid
static float4 gen_strobeGrid(float2 px, constant GenU& u, texture2d<float> spec) {
    float2 p = aspectP(px, u.res);
    float2 ext = halfExt(u.res);
    const float cells = 5.0;                     // cells across the short side
    float cs = 1.0 / cells;
    float2 g = (p + ext) / cs;
    float2 id = floor(g);
    float2 f = fract(g) - 0.5;
    float2 qd = abs(f) - 0.40;
    float d = length(max(qd, 0.0)) + min(max(qd.x, qd.y), 0.0) - 0.05;
    float pxs = 1.0 / (min(u.res.x, u.res.y) * cs);
    float fill = ss(pxs, -pxs, d);
    float3 c1 = hue3(u.hue1), c2 = hue3(u.hue2);
    float env = u.flashRate > 0.0 ? exp(-u.flashSec * 14.0) * u.flashGain : 0.0;
    float fi = float(u.flashIndex);
    float prob = (u.flashIndex % 8) == 0 ? 0.85 : 0.35;
    float lit = hash21(id * 1.31 + fi * 7.17) < prob ? 1.0 : 0.0;
    float3 hit = u.white != 0 ? float3(1.0) : (hash21(id + fi * 0.37) > 0.5 ? c1 : c2);
    float3 col = hit * lit * env * (fill * 1.1 + exp(-max(d, 0.0) * 16.0) * 0.45);
    float3 amb = mix(c1, c2, hash21(id)) * (0.05 + 0.08 * u.bass);
    float outline = exp(-abs(d) / (pxs * 1.5));
    col += amb * fill * 0.6 + amb * outline * 2.5;
    return coverage(col * u.intensity);
}

// ---------------------------------------------------------------- Beat rings
static float4 gen_beatRings(float2 px, constant GenU& u, texture2d<float> spec) {
    float2 p = aspectP(px, u.res);
    float r = length(p);
    float a = atan2(p.y, p.x);
    float sp = specAt(spec, 0.04 + 0.5 * abs(a) / PI);
    float3 c1 = hue3(u.hue1), c2 = hue3(u.hue2);
    float pxw = 1.0 / min(u.res.x, u.res.y);
    float grow = mix(0.7, 1.35, saturate(u.speed * 0.5));
    float3 col = float3(0.0);
    for (int k = 0; k < 8; k++) {
        float age = float(k) + u.phase;                       // beats since this ring was born
        float radius = 0.02 + 0.22 * pow(age, 0.85) * grow;
        radius += sp * 0.06 * exp(-age * 0.5);
        float th = 0.003 + 0.016 * exp(-age * 1.2) + (k == 0 ? u.kick * 0.012 : 0.0);
        float d = abs(r - radius);
        float inten = exp(-age * 0.42);
        float3 rc = ((u.beatCount - k) & 1) != 0 ? c1 : c2;
        col += rc * (ss(th + pxw, th - pxw, d) * 1.3 + exp(-d * 32.0) * 0.3) * inten;
    }
    col += mix(c1, c2, 0.5) * exp(-r * 9.0) * (0.25 + 1.4 * u.kick);
    return coverage(col * u.intensity);
}

// ---------------------------------------------------------------- Warp stars
static float4 gen_warpStars(float2 px, constant GenU& u, texture2d<float> spec) {
    float2 p = aspectP(px, u.res);
    float m = min(u.res.x, u.res.y);
    float travel = u.time * (0.5 + 0.6 * u.buildup) + (float(u.beatCount % 512) + easeOutCubic(u.phase * 2.0)) * 0.12;
    float stretch = 0.05 + 0.25 * u.kick + 0.12 * exp(-u.phase * 4.0);
    float3 c1 = hue3(u.hue1), c2 = hue3(u.hue2);
    float2 dir = normalize(p + float2(1e-5, 0.0));
    float2 nrm = float2(-dir.y, dir.x);
    float3 col = float3(0.0);
    const int L = 5;
    for (int i = 0; i < L; i++) {
        float z = fract(float(i) / float(L) + travel * 0.2);
        float scale = mix(22.0, 1.4, z);
        float fade = ss(0.0, 0.3, z) * (1.0 - ss(0.85, 1.0, z));
        float2 sp = p * scale + float2(float(i) * 17.3, float(i) * 9.1);
        float2 id = floor(sp);
        float2 f = fract(sp) - 0.5;
        float h = hash21(id + float(i) * 3.1);
        float2 off = (float2(hash21(id + 0.37), hash21(id + 1.71)) - 0.5) * 0.3;
        float2 q = f - off;
        float along = dot(q, dir);
        float perp = dot(q, nrm);
        float len = min(0.34, stretch * (0.4 + z) * 1.6);
        float sd = length(float2(perp, max(abs(along) - len, 0.0)));
        float w = 1.7 * scale / m;
        float star = exp(-(sd * sd) / (w * w)) * (h > 0.35 ? 1.0 : 0.0);
        float3 sc = mix(float3(1.0), h > 0.7 ? c1 : c2, 0.5);
        col += sc * star * fade * (0.7 + 2.2 * z);
    }
    float neb = fbm3(p * 1.4 + float2(u.time * 0.03, 0.0));
    col += mix(c2, c1, neb) * 0.07 * neb * (1.0 + u.bass);
    col += mix(c1, float3(1.0), 0.4) * exp(-length(p) * 7.0) * (0.15 + 0.6 * u.kick);
    return coverage(col * u.intensity);
}

// ---------------------------------------------------------------- Spectrum
static float4 gen_spectrum(float2 px, constant GenU& u, texture2d<float> spec) {
    float2 uv = px / u.res;
    bool vert = u.res.y > u.res.x;
    // q.x runs along the long axis (frequency), q.y across (level).
    float2 q = vert ? float2(uv.y, uv.x) : uv;
    float2 res = vert ? u.res.yx : u.res;
    const float bars = 48.0;
    const float halfBars = 24.0;
    float xm = abs(q.x - 0.5) * 2.0;                 // mirrored: bass in the centre
    float idx = floor(xm * halfBars);
    float local = fract(xm * halfBars);
    float v = specAt(spec, 0.02 + 0.8 * (idx + 0.5) / halfBars);
    v = pow(saturate(v), 0.8) * (0.85 + 0.3 * u.kick) * 0.92;
    float dy = abs(q.y - 0.5) * 2.0;
    float lx = bars / res.x;                         // one pixel in "local" units
    float barMask = 1.0 - ss(0.36 - lx, 0.36 + lx, abs(local - 0.5));
    const float segs = 26.0;
    float segF = fract(dy * segs);
    float segMask = 1.0 - ss(0.68, 0.68 + segs * 2.0 / res.y, segF);
    float lit = 1.0 - ss(v - 0.004, v + 0.004, dy);
    float3 c1 = hue3(u.hue1), c2 = hue3(u.hue2);
    float3 bc = mix(c1, c2, saturate(dy / max(v, 0.05)));
    float3 col = bc * barMask * segMask * lit * (0.55 + 0.7 * dy);
    float cap = exp(-abs(dy - v - 0.015) * res.y * 0.2) * barMask;
    col += mix(c2, float3(1.0), 0.5) * cap;
    col += bc * barMask * exp(-max(dy - v, 0.0) * 12.0) * 0.16;
    col += mix(c1, c2, 0.5) * exp(-dy * res.y * 0.12) * 0.7;
    return coverage(col * u.intensity);
}

// ---------------------------------------------------------------- Scanlines
static float4 gen_scanlines(float2 px, constant GenU& u, texture2d<float> spec) {
    float2 uv = px / u.res;
    float3 c1 = hue3(u.hue1), c2 = hue3(u.hue2);
    float rows = max(24.0, floor(u.res.y / min(u.res.x, u.res.y) * 36.0));
    float row = floor(uv.y * rows);
    float rowF = fract(uv.y * rows);
    float jitter = (hash11(row * 3.7 + float(u.beatCount)) - 0.5) * u.high * 0.08;
    float x = uv.x + jitter;
    float bin = abs((row + 0.5) / rows - 0.5) * 2.0;
    float sv = specAt(spec, 0.03 + 0.8 * bin);
    float lineMask = 1.0 - ss(0.22, 0.22 + rows * 2.0 / u.res.y, abs(rowF - 0.5));
    float dirX = hash11(row * 2.1) > 0.5 ? 1.0 : -1.0;
    float dash = ss(0.25, 0.75, fract(x * (4.0 + 8.0 * hash11(row)) - u.time * (0.2 + hash11(row * 1.3)) * dirX));
    float3 col = mix(c1, c2, bin) * lineMask * (0.06 + sv * 1.4) * (0.45 + 0.55 * dash);
    // Beat sweep: a bright bar crosses the screen once per beat, alternating direction.
    float yy = (u.beatCount & 1) != 0 ? 1.0 - uv.y : uv.y;
    float pos = easeOutCubic(u.phase) * 1.3 - 0.15;
    float d = yy - pos;
    float band = exp(-d * d * 900.0) + (d < 0.0 ? exp(d * 9.0) * 0.3 : 0.0);
    col += (c2 * 1.2 + 0.25) * band * (0.65 + 0.8 * u.kick);
    col *= 0.78 + 0.22 * sin(px.y * PI * 0.5);       // CRT fine lines (4 px period)
    return coverage(col * u.intensity);
}

// ---------------------------------------------------------------- Color flash
static float4 gen_colorFlash(float2 px, constant GenU& u, texture2d<float> spec) {
    float2 p = aspectP(px, u.res);
    float3 c1 = hue3(u.hue1), c2 = hue3(u.hue2);
    float env = u.flashRate > 0.0 ? exp(-u.flashSec * 6.0) * u.flashGain : 0.0;
    int k = u.flashIndex;
    float3 fc = (k & 1) != 0 ? c2 : c1;
    if (u.white != 0 && (k % 4) == 3) { fc = float3(1.0); }
    float shape = 1.0 - 0.35 * ss(0.0, 1.2, length(p));
    float3 bg = mix(c1, c2, 0.5 + 0.5 * sin(u.time * 0.5 + p.x * 1.5)) * (0.04 + 0.06 * u.bass);
    return opaqueC((bg + fc * env * shape) * u.intensity);
}
"""#
}
