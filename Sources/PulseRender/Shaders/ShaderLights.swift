// Light-mode generators: the screen behaves like a lighting fixture.
// Flash timing (`flashRate/flashIndex/flashSec/flashPeriod`) is computed on the
// CPU from the beat clock and already passed through the strobe limiter.

extension ShaderSource {
    static let lights = #"""
// ---------------------------------------------------------------- Wash
static float4 gen_lightWash(float2 px, constant GenU& u, texture2d<float> spec) {
    float2 uv = px / u.res;
    float3 cur = mix(lightColor(u, 0), lightColor(u, 1), 0.25 * uv.x);
    if (u.paletteBars > 0) {
        // Cross-fade from the previous palette over the first beat of a palette change.
        float pb = float(u.paletteBars);
        float since = fmod(u.bar, pb);
        int prevPal = paletteIndex(u, -u.paletteBars);
        float3 prev = mix(paletteColor(prevPal, 0), paletteColor(prevPal, 1), 0.25 * uv.x);
        cur = mix(prev, cur, ss(0.0, 0.25, since));
    }
    float breath = 0.82 + 0.18 * u.bass;
    float hot = 1.0 - 0.3 * length(uv - 0.5);
    return opaqueC(cur * breath * hot * u.intensity);
}

// ---------------------------------------------------------------- Strobe
static float4 gen_lightStrobe(float2 px, constant GenU& u, texture2d<float> spec) {
    float on = 0.0;
    if (u.flashRate > 0.0) {
        on = (u.flashSec < 0.03 ? 1.0 : exp(-(u.flashSec - 0.03) * 70.0)) * u.flashGain;
    }
    float3 c = u.white != 0 ? float3(1.0) : lightColor(u, u.flashIndex % 3);
    return opaqueC(c * on * u.intensity);
}

// ---------------------------------------------------------------- Chase
static bool chaseLit(int pattern, int step, int idx, int n, float seed) {
    switch (pattern) {
        case 1: {                                               // ping-pong
            if (n == 1) { return true; }
            int P = 2 * n - 2;
            int k = ((step % P) + P) % P;
            return (k < n ? k : P - k) == idx;
        }
        case 2: {                                               // random
            int a = int(hash11(float(step) * 1.618 + seed * 13.0) * float(n));
            return min(a, n - 1) == idx;
        }
        case 3: {                                               // centre-out
            int halfN = (n + 1) / 2;
            int k = ((step % halfN) + halfN) % halfN;
            float d = abs(float(idx) - float(n - 1) * 0.5);
            return int(floor(d)) == k;
        }
        default:                                                // left -> right
            return ((step % n) + n) % n == idx;
    }
}

static float4 gen_lightChase(float2 px, constant GenU& u, texture2d<float> spec) {
    float2 uv = px / u.res;
    int n = clamp(u.fixtures, 1, 32);
    float fn = float(n);
    bool vert = u.vertical != 0;
    float s = vert ? uv.x : uv.y;
    int idx = min(int(s * fn), n - 1);
    float local = fract(s * fn);
    float bright = 0.0;
    if (u.flashRate > 0.0) {
        for (int j = 0; j < 4; j++) {
            if (chaseLit(u.pattern, u.flashIndex - j, idx, n, u.seed)) {
                float tsec = u.flashSec + float(j) * u.flashPeriod;
                // Without hard flashes the chase keeps moving, softer and smoother.
                float hard = exp(-tsec * 7.0);
                float soft = 0.35 * exp(-tsec * 2.5);
                bright = max(bright, mix(soft, hard, u.flashGain));
            }
        }
    }
    float pxs = fn / (vert ? u.res.x : u.res.y);
    float mask = ss(0.04, 0.04 + 2.0 * pxs, local) * (1.0 - ss(0.96 - 2.0 * pxs, 0.96, local));
    float across = vert ? uv.y : uv.x;
    float hot = 0.75 + 0.25 * (1.0 - abs(local - 0.5) * 2.0) * (0.8 + 0.2 * sin(across * PI));
    float3 c = u.white != 0 ? float3(1.0) : lightColor(u, idx & 1);
    return opaqueC(c * mask * hot * (0.035 + bright) * u.intensity);
}

// ---------------------------------------------------------------- Bar sweep (moving heads)
static float4 gen_lightSweep(float2 px, constant GenU& u, texture2d<float> spec) {
    float2 p = aspectP(px, u.res);
    float2 ext = halfExt(u.res);
    int n = clamp(u.fixtures, 1, 12);
    float haze = 0.55 + 0.45 * fbm3(p * 2.0 + float2(u.time * 0.1, u.time * 0.03));
    int mode = (u.barCount / 2) % 3;          // parallel / fan / mirror, changes every 2 bars
    float lfo = u.bar * 0.5 * TAU;            // one sweep cycle per 2 bars, beat-locked
    float accent = 0.8 + 0.3 * exp(-u.phase * 3.0);
    float3 col = float3(0.0);
    for (int i = 0; i < n; i++) {
        float fi = n > 1 ? float(i) / float(n - 1) : 0.5;
        float2 src = float2(mix(-ext.x * 0.85, ext.x * 0.85, fi), ext.y + 0.02);
        float off = mode == 0 ? 0.0 : (mode == 1 ? fi * PI : (fi < 0.5 ? 0.0 : PI));
        float ang = -1.5707963 + 0.55 * sin(lfo + off);
        float2 dir = float2(cos(ang), sin(ang));
        float2 q = p - src;
        float3 c = u.white != 0 ? float3(1.0) : lightColor(u, i & 1);
        float lq = length(q);
        if (lq < 0.25) { col += c * exp(-lq * 28.0) * 1.1; }  // lens
        float along = dot(q, dir);
        if (along <= 0.0) { continue; }
        float perp = abs(q.x * dir.y - q.y * dir.x);
        float width = 0.012 + along * 0.075;
        if (perp > width) { continue; }
        float beam = (1.0 - ss(width * 0.35, width, perp)) * exp(-along * 0.45);
        float core = exp(-(perp * perp) / (width * width * 0.04)) * 0.55 * exp(-along * 0.9);
        col += c * (beam * 0.5 * haze + core) * accent;
    }
    return opaqueC(col * u.intensity);
}

// ---------------------------------------------------------------- Blinder (downbeat hits)
static float4 gen_lightBlinder(float2 px, constant GenU& u, texture2d<float> spec) {
    float2 p = aspectP(px, u.res);
    float2 ext = halfExt(u.res);
    float env = 0.0;
    if (u.flashRate > 0.0) {
        env = (u.flashSec < 0.02 ? 1.0 : exp(-(u.flashSec - 0.02) * 3.2)) * u.flashGain;   // tungsten-like decay
    }
    float3 warm = float3(1.0, 0.78, 0.48);
    float3 c = u.white != 0 ? warm : lightColor(u, 0);
    float cols = max(2.0, round(ext.x / ext.y * 2.0));
    float rows = max(2.0, round(ext.y / ext.x * 2.0));
    float2 cellSz = 2.0 * ext / float2(cols, rows);
    float2 g = (p + ext) / cellSz;
    float2 fp = (fract(g) - 0.5) * cellSz;
    float rr = length(fp) / (0.42 * min(cellSz.x, cellSz.y));
    float lamp = 1.0 - ss(0.85, 1.0, rr);
    float hot = exp(-rr * rr * 2.5);
    float glow = exp(-rr * 1.6);
    float filament = 0.03 + 0.04 * u.bass;
    float3 col = c * (lamp * (filament + env * (0.6 + 0.6 * hot)) + glow * env * 0.5 + env * 0.25);
    return opaqueC(col * u.intensity);
}
"""#
}
