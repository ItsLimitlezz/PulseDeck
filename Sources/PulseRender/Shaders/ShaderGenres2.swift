// Second batch of generators: aurora … ink, plus the monochrome techno toolkit
// (dotMatrix, wireframe, slashBars, scribbleSphere). The techno four are white
// on black with only a light hue tint, so they read as stark B&W and look right
// at saturation 0.

extension ShaderSource {
    static let genres2 = #"""
// ---------------------------------------------------------------- Aurora
static float4 gen_aurora(float2 px, constant GenU& u, texture2d<float> spec) {
    float2 p = aspectP(px, u.res);
    float2 ext = halfExt(u.res);
    float t = u.time * 0.12;
    float3 c1 = hue3(u.hue1), c2 = hue3(u.hue2);
    float3 col = mix(float3(0.0, 0.01, 0.03), float3(0.01, 0.0, 0.04), saturate(p.y / ext.y * 0.5 + 0.5));
    col += step(0.996, hash21(floor(px / 2.5))) * 0.5 * saturate(p.y / ext.y + 0.6);
    for (int i = 0; i < 3; i++) {
        float fi = float(i);
        float x = p.x * (0.9 + 0.25 * fi);
        float base = -0.15 + 0.16 * fi + 0.18 * (fbm3(float2(x * 1.3 + t + fi * 3.1, fi)) - 0.5)
                   + 0.05 * sin(x * 2.0 - t * 3.0 + fi);
        float d = p.y - base;
        if (d < -0.05) { continue; }
        float edge = ss(-0.02, 0.01, d);
        float rays = 0.45 + 0.55 * vnoise(float2(x * 26.0 + t * 4.0 + fi * 11.0, fi + t * 0.5));
        float up = exp(-max(d, 0.0) * (3.0 - fi * 0.6)) * rays;
        float glow = edge * up * (0.55 + 0.6 * u.bass + 0.25 * u.kick);
        float3 rc = mix(c1, c2, saturate(d * 2.2 + fi * 0.15));
        col += rc * glow * (0.9 - fi * 0.2);
        col += mix(c1, float3(1.0), 0.4) * exp(-abs(d) * 90.0) * 0.25 * (1.0 - fi * 0.3);
    }
    return opaqueC(col * u.intensity);
}

// ---------------------------------------------------------------- Metaballs
static float4 gen_metaballs(float2 px, constant GenU& u, texture2d<float> spec) {
    float2 p = aspectP(px, u.res);
    float2 ext = halfExt(u.res);
    float t = u.time * 0.5;
    float field = 0.0;
    float2 grad = float2(0.0);
    float hueW = 0.0;
    const int N = 7;
    for (int i = 0; i < N; i++) {
        float fi = float(i);
        float2 c = float2(sin(t * (0.6 + 0.13 * fi) + fi * 1.7) * ext.x * 0.65,
                          cos(t * (0.5 + 0.11 * fi) + fi * 2.3) * ext.y * 0.6);
        float r = 0.11 + 0.04 * sin(fi * 3.3) + 0.06 * u.bass + 0.03 * u.kick * (i % 2 == 0 ? 1.0 : 0.0);
        float2 d = p - c;
        float dd = dot(d, d) + 1e-4;
        float f = r * r / dd;
        field += f;
        grad += -2.0 * f * d / dd;
        hueW += f * fi / float(N - 1);
    }
    float3 c1 = hue3(u.hue1), c2 = hue3(u.hue2);
    float h = hueW / max(field, 1e-4);
    float3 base = mix(c1, c2, h);
    float pxw = 2.0 / min(u.res.x, u.res.y);
    float g = length(grad);
    float sd = (1.0 - field) / max(g, 1e-3);            // approx. distance to the surface
    float inside = 1.0 - ss(-pxw, pxw, sd);
    float3 n = normalize(float3(-grad * 0.08, 1.0));
    float diff = saturate(dot(n, normalize(float3(-0.4, 0.5, 0.8))));
    float specl = pow(saturate(dot(reflect(float3(0, 0, -1), n), normalize(float3(-0.3, 0.4, 0.85)))), 24.0);
    float3 col = base * inside * (0.25 + 0.75 * diff) + float3(1.0) * specl * inside * 0.8;
    col += base * exp(-max(sd, 0.0) * 30.0) * (1.0 - inside) * 0.5;
    return coverage(col * u.intensity);
}

// ---------------------------------------------------------------- Lightning
static float boltX(float y, float seed, float x0) {
    return x0 + (fbm3(float2(y * 2.2, seed)) - 0.5) * 0.55 + (vnoise(float2(y * 18.0, seed * 3.1)) - 0.5) * 0.05;
}

static float4 gen_lightning(float2 px, constant GenU& u, texture2d<float> spec) {
    float2 p = aspectP(px, u.res);
    float2 ext = halfExt(u.res);
    float m = min(u.res.x, u.res.y);
    float3 c1 = hue3(u.hue1), c2 = hue3(u.hue2);
    float3 col = float3(0.0);
    for (int k = 0; k < 2; k++) {
        float age = u.phase + float(k);                   // beats since the strike
        int beatId = u.beatCount - k;
        float bs = float(beatId % 4096);
        // flicker in the first moments, then afterglow
        float fl = step(0.35, hash11(floor(age * 32.0) + bs * 7.0));
        float env = age < 0.15 ? (0.6 + 0.4 * fl) : exp(-(age - 0.15) * 4.0) * 0.5;
        env *= (0.6 + 0.6 * u.kick) * (k == 0 ? 1.0 : 0.6);
        int bolts = 1 + int(hash11(bs * 1.3) * 2.99);
        for (int b = 0; b < 3; b++) {
            if (b >= bolts) { break; }
            float seed = bs * 3.7 + float(b) * 11.3;
            float x0 = (hash11(seed) - 0.5) * 2.0 * ext.x * 0.7;
            if (abs(p.x - x0) > 0.75) { continue; }          // beyond the bolt's and branch's reach
            float d = abs(p.x - boltX(p.y, seed, x0));
            // branch: starts part-way down, drifts sideways
            float by = ext.y * (0.4 - hash11(seed + 2.0) * 0.8);
            if (p.y < by) {
                float side = hash11(seed + 5.0) > 0.5 ? 1.0 : -1.0;
                float bx = boltX(by, seed, x0) + side * (by - p.y) * 0.5 + (fbm3(float2(p.y * 5.0, seed + 9.0)) - 0.5) * 0.12;
                float fade = exp(-(by - p.y) * 3.0);
                d = min(d, abs(p.x - bx) / max(fade, 0.2));
            }
            float core = exp(-(d * d) * m * m / 3.0);
            float halo = exp(-d * 30.0) * 0.45 + exp(-d * 6.0) * 0.08;
            col += (float3(1.0) * core + mix(c1, c2, 0.3) * halo) * env;
        }
        col += c2 * 0.12 * env * u.flashGain * (k == 0 ? 1.0 : 0.0);   // sky lit by the strike
    }
    return coverage(col * u.intensity);
}

// ---------------------------------------------------------------- Terrain (wireframe ridgelines)
static float4 gen_terrain(float2 px, constant GenU& u, texture2d<float> spec) {
    float2 p = aspectP(px, u.res);
    float2 ext = halfExt(u.res);
    float m = min(u.res.x, u.res.y);
    float3 c1 = hue3(u.hue1), c2 = hue3(u.hue2);
    float yh = ext.y * 0.35;                              // horizon
    float travel = u.time * 0.9 + (float(u.beatCount % 256) + easeOutCubic(u.phase * 2.0)) * (0.35 + 0.35 * u.buildup);
    float fr = fract(travel);
    float rowBase = floor(travel);
    float3 col = mix(float3(0.0), c2 * 0.06, ss(yh - 0.4, yh, p.y)) * step(p.y, yh);
    col += c2 * 0.1 * exp(-abs(p.y - yh) * 30.0);
    float lineW = 1.3 / m;
    const int ROWS = 32;
    for (int k = 0; k < ROWS; k++) {                      // near → far; nearer ridges occlude farther ones
        float fk = float(k) + 1.0 - fr;
        float z = 0.35 + fk * 0.22;
        float x = p.x * z;
        float rowId = rowBase + float(ROWS - k);
        float sp = specAt(spec, 0.03 + 0.6 * saturate(abs(x) / (ext.x * 3.0)));
        float2 hq = float2(x * 1.4, rowId * 0.37);
        float h = (vnoise(hq) * 0.65 + vnoise(hq * 2.3 + 7.1) * 0.35 - 0.3) * 0.45 + sp * 0.4 * exp(-abs(x) * 0.6);
        h *= ss(0.0, 0.6, abs(x)) * 0.7 + 0.3;            // valley in the middle
        float yRidge = yh - 0.35 / z + h / z;
        float d = abs(p.y - yRidge);
        float fade = exp(-fk * 0.05);
        col += mix(c1, float3(1.0), 0.25) * (exp(-(d * d) / (lineW * lineW)) * 1.2 + exp(-d * m * 0.08) * 0.12)
             * fade * (0.9 + 0.5 * u.kick);
        // Below this ridge the pixel lies on this (nearer) slope: everything farther is hidden.
        if (p.y < yRidge - lineW * 2.0) { break; }
    }
    return opaqueC(col * u.intensity);
}

// ---------------------------------------------------------------- Digital rain (procedural block glyphs)
static float glyphBit(float2 cell, float glyph) {
    // 5×7 dot glyph from a hash; centre column biased on for a "character" feel.
    float2 g = floor(cell * float2(5.0, 7.0));
    float bitH = hash21(g + glyph * 17.31);
    float bias = (g.x == 2.0) ? 0.25 : 0.0;
    return step(0.55 - bias, bitH);
}

static float4 gen_digitalRain(float2 px, constant GenU& u, texture2d<float> spec) {
    float m = min(u.res.x, u.res.y);
    float cw = max(8.0, m / 42.0);
    float ch = cw * 1.35;
    float2 cell = floor(px / float2(cw, ch));
    float2 f = fract(px / float2(cw, ch));
    float colId = cell.x;
    float ch1 = hash11(colId * 1.71);
    float rowsPerBeat = (1.5 + 3.0 * ch1) * max(0.25, u.speed);
    float rows = u.res.y / ch;
    float period = rows + 12.0 + floor(ch1 * 20.0);
    float head = fmod(u.beat * rowsPerBeat + ch1 * period, period);
    float dist = head - cell.y;                           // rows behind the head
    float3 c1 = hue3(u.hue1), c2 = hue3(u.hue2);
    float3 col = float3(0.0);
    if (dist >= 0.0 && dist < 26.0) {
        float glyph = hash21(cell + floor(u.beat * 8.0 + hash11(cell.y + colId) * 8.0) * 0.13);
        float2 gf = (f - float2(0.1, 0.08)) / float2(0.8, 0.84);
        float bit = (all(gf >= 0.0) && all(gf < 1.0)) ? glyphBit(gf, glyph) : 0.0;
        float trail = exp(-dist * 0.16);
        float isHead = dist < 1.0 ? 1.0 : 0.0;
        float3 gc = mix(c1, c2, saturate(dist / 26.0));
        col = mix(gc, float3(1.0), isHead * 0.8) * bit * (trail * (0.8 + 0.4 * u.high) + isHead * (0.6 + u.kick));
    }
    col += c1 * 0.015;
    return coverage(col * u.intensity);
}

// ---------------------------------------------------------------- Sunburst
static float4 gen_sunburst(float2 px, constant GenU& u, texture2d<float> spec) {
    float2 p = aspectP(px, u.res);
    float r = length(p);
    float a = atan2(p.y, p.x);
    float3 c1 = hue3(u.hue1), c2 = hue3(u.hue2);
    float rays = 16.0;
    float rot = u.bar * 0.125 * TAU * (0.5 + 0.5 * u.speed) + easeOutCubic(u.phase * 2.0) * 0.12;
    float s = fract((a + rot) / TAU * rays);
    float pxa = rays / TAU / max(r * min(u.res.x, u.res.y), 1.0) * 1.5;
    float wedge = ss(0.5 - pxa, 0.5 + pxa, s) * (1.0 - ss(1.0 - pxa, 1.0, s)) + (1.0 - ss(0.0, pxa, s)) * 0.0;
    float burst = exp(-u.phase * 3.5);
    float reach = 0.55 + 0.6 * burst + 0.2 * u.bass;
    float fall = exp(-max(r - reach * 0.3, 0.0) * (2.2 - burst));
    float3 col = mix(c2 * 0.25, c1, wedge) * fall * (0.6 + 0.6 * burst);
    col += mix(c1, float3(1.0, 0.95, 0.8), 0.6) * exp(-r * (9.0 - 4.0 * burst)) * (0.8 + u.kick);
    col += c1 * exp(-abs(r - burst * 0.6 - 0.05) * 40.0) * burst * 0.6;   // shock ring
    return opaqueC(col * u.intensity);
}

// ---------------------------------------------------------------- Liquid metal (fake chrome)
static float4 gen_liquidMetal(float2 px, constant GenU& u, texture2d<float> spec) {
    float2 p = aspectP(px, u.res);
    float t = u.time * 0.4;
    // Height: slow flowing noise + rings from the last two kicks.
    float2 q = p * 1.6 + float2(fbm3(p * 1.2 + t * 0.3), fbm3(p * 1.2 - t * 0.25 + 4.0)) * 0.8;
    float3 c1 = hue3(u.hue1), c2 = hue3(u.hue2);
    float2 g = float2(0.0);
    for (int k = 0; k < 2; k++) {
        float age = u.phase + float(k);
        float bs = float((u.beatCount - k) % 4096);
        float2 c = (float2(hash11(bs * 1.3), hash11(bs * 2.7)) - 0.5) * 0.9;
        float2 d = p - c;
        float r = length(d) + 1e-4;
        float front = age * 0.5;
        float w = cos((r - front) * 38.0) * exp(-abs(r - front) * 7.0) * exp(-age * 1.2) * (0.6 + 0.6 * u.kick);
        g += (d / r) * w * 1.4;
    }
    float2 qs = q * 0.55;
    const float hstep = 0.06;
    float h0 = fbm3(qs);
    float hx = fbm3(qs + float2(hstep, 0.0));
    float hy = fbm3(qs + float2(0.0, hstep));
    g += float2(hx - h0, hy - h0) / hstep * 0.22;
    float3 n = normalize(float3(-g * 0.6, 1.0));
    float3 rv = reflect(float3(0.0, 0.0, -1.0), n);
    // Studio environment seen in the chrome: the image's own vertical position
    // plus the bent normal picks a band of a bright sky / dark floor with light strips.
    float y = p.y * 0.8 + rv.y * 2.2;
    float x = p.x * 0.4 + rv.x * 2.0;
    float sky = ss(-0.08, 0.08, y);
    float3 env = mix(float3(0.015), float3(0.75), sky) * (0.7 + 0.3 * ss(0.0, 0.8, y));
    env += float3(1.0) * pow(0.5 + 0.5 * sin(y * 7.0 + 1.0), 18.0) * 1.1 * sky;      // softbox strips
    env += float3(1.0) * pow(0.5 + 0.5 * sin(x * 5.0 + t), 30.0) * 0.6;
    env += mix(c1, c2, 0.5 + 0.5 * sin(x)) * 0.35 * (1.0 - sky);                         // coloured floor bounce
    float fres = pow(1.0 - saturate(n.z), 2.0);
    float3 col = env * mix(float3(1.0), mix(c1, c2, 0.5 + 0.5 * n.x), 0.25) + fres * 0.25;
    return opaqueC(col * u.intensity);
}

// ---------------------------------------------------------------- Ink in water
static float4 gen_ink(float2 px, constant GenU& u, texture2d<float> spec) {
    float2 p = aspectP(px, u.res);
    float t = u.time * 0.1;
    float3 c1 = hue3(u.hue1), c2 = hue3(u.hue2);
    float3 col = float3(0.0);
    for (int k = 0; k < 3; k++) {                         // a new drop per bar, three alive
        float age = u.barPhase + float(k);                // bars since the drop
        float bs = float((u.barCount - k) % 4096);
        float2 c = (float2(hash11(bs * 1.9), hash11(bs * 3.3)) - 0.5) * float2(1.2, 0.7);
        float2 d = p - c;
        float radius0 = 0.1 + 0.34 * sqrt(age) * 1.15;
        if (length(d) > radius0 * 1.25 + 0.25 * (0.5 + age)) { continue; }   // outside this drop's reach
        float2 w = float2(fbm3(d * 2.5 + float2(t, bs)), fbm3(d * 2.5 + float2(bs, -t) + 5.2));
        float r = length(d + (w - 0.5) * 0.35 * (0.5 + age));
        float radius = 0.1 + 0.34 * sqrt(age) * (1.0 + 0.15 * u.bass);
        float body = 1.0 - ss(radius * 0.6, radius, r);
        float tendril = ss(0.4, 0.7, fbm3(d * 4.0 + w * 2.0 + t * 2.0));
        float dens = body * (0.35 + 0.65 * tendril) * exp(-age * 0.7);
        float rim = exp(-abs(r - radius * 0.85) * 22.0) * exp(-age * 0.9) * 0.6;
        float3 ic = (int(bs) & 1) != 0 ? c1 : c2;
        col = col * (1.0 - dens * 0.6) + ic * (dens + rim) * (0.7 + 0.3 * u.mid);
    }
    return opaqueC(col * u.intensity);
}

// ---------------------------------------------------------------- Techno: dot matrix shapes
static float shapeSDF(int s, float2 p) {
    switch (s) {
        case 0: return length(p) - 0.36;                                          // circle
        case 1: { float2 d = abs(p) - 0.3; return length(max(d, 0.0)) + min(max(d.x, d.y), 0.0); }   // square
        case 2: {                                                                  // triangle
            const float k = 1.7320508;
            float2 q = float2(abs(p.x) - 0.38, -p.y + 0.38 / k);
            if (q.x + k * q.y > 0.0) { q = float2(q.x - k * q.y, -k * q.x - q.y) / 2.0; }
            q.x -= clamp(q.x, -0.76, 0.0);
            return -length(q) * sign(q.y);
        }
        case 3: return abs(length(p) - 0.3) - 0.08;                                // ring
        case 4: { float2 d = abs(p);                                               // cross
                  float a = max(d.x - 0.36, d.y - 0.09), b = max(d.x - 0.09, d.y - 0.36);
                  return min(a, b); }
        default: {                                                                 // arch / house
            float2 d = abs(p - float2(0.0, -0.08)) - float2(0.28, 0.22);
            float box = length(max(d, 0.0)) + min(max(d.x, d.y), 0.0);
            float roof = max(abs(p.x) * 0.9 + (p.y - 0.42), -(p.y - 0.12));
            float door = max(abs(p.x) - 0.08, abs(p.y + 0.18) - 0.12);
            return max(min(box, roof), -door);
        }
    }
}

static float4 gen_dotMatrix(float2 px, constant GenU& u, texture2d<float> spec) {
    float2 p = aspectP(px, u.res);
    float2 ext = halfExt(u.res);
    const float dots = 30.0;                              // across the short side
    float pitch = 1.0 / dots;
    float2 g = (p + ext) / pitch;
    float2 cell = floor(g);
    float2 f = fract(g) - 0.5;
    float2 cc = (cell + 0.5) * pitch - ext;               // dot centre
    int shapeA = (int(hash11(float(u.barCount % 4096) * 1.37 + u.seed) * 6.0)) % 6;
    int shapeB = (int(hash11(float((u.barCount - 1) % 4096) * 1.37 + u.seed) * 6.0)) % 6;
    float morph = ss(0.0, 0.2, u.barPhase);
    float scale = 1.0 + 0.08 * exp(-u.phase * 5.0) * u.kick;
    float sd = mix(shapeSDF(shapeB, cc / scale), shapeSDF(shapeA, cc / scale), morph);
    float lit = sd < 0.0 ? 1.0 : 0.0;
    float sub = floor(u.beat * 4.0);
    float drop = hash21(cell * 1.37 + sub * 0.91) < (0.06 + 0.45 * u.high * u.flashGain) ? 0.0 : 1.0;
    float flick = 0.75 + 0.25 * hash21(cell + floor(u.beat * 16.0));
    float pxs = 1.0 / (min(u.res.x, u.res.y) * pitch);
    float2 q = abs(f) - 0.34;
    float dotMask = 1.0 - ss(-pxs, pxs, max(q.x, q.y));
    float bright = (0.75 + 0.5 * u.kick + 0.25 * exp(-u.phase * 6.0)) * flick;
    float3 white = mix(float3(1.0), hue3(u.hue1), 0.12);
    float3 col = white * dotMask * (lit * drop * bright + 0.035);
    return opaqueC(col * u.intensity);
}

// ---------------------------------------------------------------- Techno: jittery wireframe solids
constant float3 kCubeV[8] = { float3(-1,-1,-1), float3(1,-1,-1), float3(1,1,-1), float3(-1,1,-1),
                              float3(-1,-1,1), float3(1,-1,1), float3(1,1,1), float3(-1,1,1) };
constant int2 kCubeE[12] = { int2(0,1), int2(1,2), int2(2,3), int2(3,0), int2(4,5), int2(5,6),
                             int2(6,7), int2(7,4), int2(0,4), int2(1,5), int2(2,6), int2(3,7) };
constant float3 kOctV[6] = { float3(1.4,0,0), float3(-1.4,0,0), float3(0,1.4,0), float3(0,-1.4,0),
                             float3(0,0,1.4), float3(0,0,-1.4) };
constant int2 kOctE[12] = { int2(0,2), int2(0,3), int2(0,4), int2(0,5), int2(1,2), int2(1,3),
                            int2(1,4), int2(1,5), int2(2,4), int2(4,3), int2(3,5), int2(5,2) };
constant float3 kIcoV[12] = { float3(-1,1.618,0), float3(1,1.618,0), float3(-1,-1.618,0), float3(1,-1.618,0),
                              float3(0,-1,1.618), float3(0,1,1.618), float3(0,-1,-1.618), float3(0,1,-1.618),
                              float3(1.618,0,-1), float3(1.618,0,1), float3(-1.618,0,-1), float3(-1.618,0,1) };
constant int2 kIcoE[30] = { int2(0,11), int2(0,5), int2(0,1), int2(0,7), int2(0,10), int2(1,5), int2(5,11),
                            int2(1,7), int2(7,10), int2(10,11), int2(1,9), int2(5,9), int2(5,4), int2(11,4),
                            int2(11,2), int2(10,2), int2(10,6), int2(7,6), int2(7,8), int2(1,8), int2(3,9),
                            int2(3,4), int2(3,2), int2(3,6), int2(3,8), int2(4,9), int2(2,4), int2(6,2),
                            int2(8,6), int2(9,8) };

static float3 solidVertex(int solid, int i) {
    if (solid == 0) { return kCubeV[i]; }
    if (solid == 1) {                                      // hexagonal prism
        float a = float(i % 6) * TAU / 6.0;
        return float3(cos(a) * 1.25, (i < 6 ? -1.0 : 1.0), sin(a) * 1.25);
    }
    if (solid == 2) { return kOctV[i]; }
    return kIcoV[i] * 0.78;
}

static int2 solidEdge(int solid, int e) {
    if (solid == 0) { return kCubeE[e]; }
    if (solid == 1) {
        if (e < 6) { return int2(e, (e + 1) % 6); }
        if (e < 12) { return int2(e, 6 + (e - 6 + 1) % 6); }
        return int2(e - 12, e - 6);
    }
    if (solid == 2) { return kOctE[e]; }
    return kIcoE[e];
}

static float segDist(float2 p, float2 a, float2 b) {
    float2 pa = p - a, ba = b - a;
    float h = saturate(dot(pa, ba) / max(dot(ba, ba), 1e-6));
    return length(pa - ba * h);
}

static float4 gen_wireframe(float2 px, constant GenU& u, texture2d<float> spec) {
    float2 p = aspectP(px, u.res);
    float m = min(u.res.x, u.res.y);
    int solid = (u.barCount / 2) % 4;
    int nv = solid == 0 ? 8 : (solid == 1 ? 12 : (solid == 2 ? 6 : 12));
    int ne = solid == 0 ? 12 : (solid == 1 ? 18 : (solid == 2 ? 12 : 30));
    // Rotation lurches forward on every beat.
    float lurch = float(u.beatCount % 4096) * 0.42 + easeOutCubic(u.phase * 3.0) * 0.42 * (0.6 + 0.8 * u.kick);
    // The projected solid always fits inside r ≈ 0.31 (plus jitter and glow): skip the rest.
    if (length(p) > 0.36) { return float4(0.0); }
    float3 col = float3(0.0);
    float lineW = (1.1 + 1.2 * u.kick) / m;
    float sub = floor(u.beat * 8.0);
    for (int echo = 0; echo < 3; echo++) {
        float fe = float(echo);
        float2 jit = (hash22(float2(sub, fe * 7.7)) - 0.5) * (fe == 0.0 ? 0.004 : 0.022);
        float ay = u.time * 0.35 + lurch + fe * 0.03;
        float ax = 0.5 + u.time * 0.17 + lurch * 0.6 - fe * 0.02;
        float cy = cos(ay), sy = sin(ay), cx = cos(ax), sx = sin(ax);
        float2 proj[12];
        for (int i = 0; i < 12; i++) {
            if (i >= nv) { break; }
            float3 v = solidVertex(solid, i);
            v = float3(cy * v.x + sy * v.z, v.y, -sy * v.x + cy * v.z);
            v = float3(v.x, cx * v.y - sx * v.z, sx * v.y + cx * v.z);
            float persp = 2.0 / (4.2 + v.z);
            proj[i] = v.xy * persp * 0.34 + jit;
        }
        float d = 1e3;
        for (int e = 0; e < 30; e++) {
            if (e >= ne) { break; }
            int2 ed = solidEdge(solid, e);
            d = min(d, segDist(p, proj[ed.x], proj[ed.y]));
        }
        float a = fe == 0.0 ? 1.0 : 0.45 - fe * 0.1;
        col += float3(1.0) * (exp(-(d * d) / (lineW * lineW)) + exp(-d * 120.0) * 0.12) * a;
    }
    col = min(col, float3(1.2)) * mix(float3(1.0), hue3(u.hue1), 0.1);
    return coverage(col * u.intensity);
}

// ---------------------------------------------------------------- Techno: slash bars (poster)
static float4 gen_slashBars(float2 px, constant GenU& u, texture2d<float> spec) {
    float2 uv = px / u.res;
    float2 p = aspectP(px, u.res);
    float bs = float(u.barCount % 4096);
    float nb = 3.0 + floor(hash11(bs * 1.31 + u.seed) * 7.0);   // bar count changes per bar
    float xs = uv.x * nb;
    float bf = fract(xs);
    float duty = 0.45 + 0.18 * hash11(floor(xs) + bs * 2.1) + 0.12 * u.kick * exp(-u.phase * 4.0);
    float aa = nb / u.res.x;
    float bars = ss(0.0, aa, bf) * (1.0 - ss(duty - aa, duty + aa, bf));
    // Diagonal slash masks: new angle/offset on every beat, XOR-ed over the bars.
    float bt = float(u.beatCount % 4096);
    float ang = (hash11(bt * 1.7) - 0.5) * 1.6 + (hash11(bt * 3.3) > 0.5 ? 0.0 : PI);
    float2 dir = float2(cos(ang), sin(ang));
    float off = (hash11(bt * 5.9) - 0.5) * 0.6;
    float s1 = dot(p, dir) - off;
    float width = 0.08 + 0.25 * hash11(bt * 7.1);
    float pxw = 1.0 / min(u.res.x, u.res.y);
    float slash = (1.0 - ss(width - pxw, width + pxw, abs(s1)));
    float halfMask = hash11(bt * 9.7) > 0.6 ? ss(-pxw, pxw, s1) : 0.0;     // sometimes flip half the frame
    float m = fmod(slash + halfMask, 2.0);
    float v = abs(bars - saturate(m));
    float3 col = mix(float3(1.0), hue3(u.hue1), 0.08) * v * (0.85 + 0.15 * u.kick);
    return opaqueC(col * u.intensity);
}

// ---------------------------------------------------------------- Techno: scribble sphere
static float4 gen_scribbleSphere(float2 px, constant GenU& u, texture2d<float> spec) {
    float2 p = aspectP(px, u.res);
    float m = min(u.res.x, u.res.y);
    float R = 0.32 * (1.0 + 0.03 * u.kick * exp(-u.phase * 5.0));
    float3 col = float3(0.0);
    float r2 = dot(p, p);
    float rot = u.time * 0.25 + u.bar * 0.05;
    float cr = cos(rot), sr = sin(rot);
    float thick = 1.3 + 2.0 * u.kick;                    // line width in pixels
    if (r2 < R * R * 1.02) {
        float z = sqrt(max(R * R - r2, 0.0));
        for (int side = 0; side < 2; side++) {           // front and back hemisphere
            float3 P = float3(p, side == 0 ? z : -z) / R;
            P = float3(cr * P.x + sr * P.z, P.y, -sr * P.x + cr * P.z);
            float lines = 0.0;
            for (int k = 0; k < 3; k++) {
                float fk = float(k);
                float3 ax = normalize(float3(sin(fk * 2.1 + 0.3), cos(fk * 1.3), sin(fk * 0.7 + 1.0)));
                float n = fbm3(P.xy * 1.3 + P.z * 1.1 + fk * 4.1 + u.time * 0.05) - 0.5;
                float n2 = vnoise(P.yz * 4.0 + fk * 2.3) - 0.5;
                float v = (dot(P, ax) + n * 1.1 + n2 * 0.18) * 4.0;
                float w = fwidth(v);
                // pixels to the nearest loop (integer level of v)
                float onLine = 1.0 - ss(0.5 * thick - 0.5, 0.5 * thick + 0.5, (0.5 - abs(fract(v) - 0.5)) / max(w, 1e-4));
                lines = max(lines, onLine);
            }
            col += float3(1.0) * lines * (side == 0 ? 0.95 : 0.28);
        }
        float rim = exp(-abs(sqrt(r2) - R) * m * 0.5);
        col += float3(1.0) * rim * 0.5;
    }
    // Floating dust
    float2 dp = p * 9.0 + float2(u.time * 0.05, u.time * 0.03);
    float2 did = floor(dp);
    float2 df = fract(dp) - 0.5 - (hash22(did) - 0.5) * 0.7;
    float dh = hash21(did + 7.0);
    float dust = exp(-dot(df, df) * m * m / (81.0 * (1.5 + dh * 2.0))) * step(0.55, dh)
               * (0.4 + 0.6 * sin(u.time * (1.0 + dh * 3.0) + dh * 20.0) * 0.5 + 0.3);
    col += float3(1.0) * dust * (0.7 + 0.5 * u.high) * ss(R * 0.9, R * 1.6, sqrt(r2));
    col = min(col, float3(1.2)) * mix(float3(1.0), hue3(u.hue1), 0.1);
    return coverage(col * u.intensity);
}
"""#
}
