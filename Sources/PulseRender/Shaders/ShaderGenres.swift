// Genre generators (smoke … prism). Same contract as `ShaderGenerators`:
// premultiplied colour + coverage alpha, aspect-correct coordinates, beat-exact
// timing from the uniforms. Saturation is applied by the entry point.

extension ShaderSource {
    static let genres = #"""
// ---------------------------------------------------------------- Smoke (tech house)
static float4 gen_smoke(float2 px, constant GenU& u, texture2d<float> spec) {
    float2 p = aspectP(px, u.res);
    float2 ext = halfExt(u.res);
    float t = u.time * 0.12;
    float2 w = float2(fbm3(p * 0.9 + float2(t * 0.6, 1.7)), fbm3(p * 0.9 + float2(4.2, -t * 0.4)));
    float fog = fbm(p * 1.4 + float2(t, t * 0.35) + 1.4 * w);
    fog = ss(0.3, 0.85, fog);
    float3 c1 = hue3(u.hue1), c2 = hue3(u.hue2);
    float floorY = p.y + ext.y;                      // 0 at the bottom edge
    float light = 0.0;
    for (int i = 0; i < 5; i++) {
        float fi = float(i);
        float x0 = (hash11(fi * 3.17 + 0.5) - 0.5) * 2.0 * ext.x * 0.85 + 0.08 * sin(u.time * 0.21 + fi * 1.9);
        float tilt = (hash11(fi * 7.3) - 0.5) * 0.5;
        float dx = p.x - (x0 + floorY * tilt);
        float width = 0.03 + floorY * 0.14;
        float shaft = exp(-dx * dx / (width * width)) * exp(-floorY * 1.1);
        // Each beat a seeded subset of shafts fires, softly.
        float on = hash11(float(u.beatCount) * 1.37 + fi * 5.1) > 0.45 ? 1.0 : 0.15;
        float env = on * (exp(-u.phase * 2.5) * 0.7 + 0.35) * (0.6 + 0.8 * u.kick);
        light += shaft * env;
    }
    float3 col = c1 * light * (0.12 + 1.5 * fog);
    col += c2 * (0.02 + 0.12 * fog * fog) + c1 * fog * 0.07 * (0.6 + 0.4 * u.bass);
    col += c1 * exp(-floorY * 7.0) * (0.08 + 0.5 * u.kick);
    return opaqueC(col * u.intensity);
}

// ---------------------------------------------------------------- Minimal pulse (dark minimal)
static float4 gen_minimalPulse(float2 px, constant GenU& u, texture2d<float> spec) {
    float2 p = aspectP(px, u.res);
    float2 ext = halfExt(u.res);
    float pxw = 1.0 / min(u.res.x, u.res.y);
    float3 c1 = hue3(u.hue1), c2 = hue3(u.hue2);
    float env = exp(-u.phase * 6.0) * 0.7 + u.kick * 0.5;
    float span = ext.x * (0.35 + 0.65 * saturate(env));
    float xfade = 1.0 - ss(span * 0.55, span, abs(p.x));
    float core = exp(-(p.y * p.y) / (pxw * pxw * 1.2));
    float glow = exp(-abs(p.y) / (0.002 + 0.035 * env));
    float3 lineCol = mix(c1, float3(1.0), saturate(env * 0.6));
    float3 col = lineCol * (core * (0.45 + 1.2 * env) + glow * (0.06 + env * 0.8)) * xfade;
    // Faint companion lines on the bar's downbeat.
    float barEnv = exp(-u.barPhase * 4.0 * 4.0) * 0.5;
    for (int s = -1; s <= 1; s += 2) {
        float y = p.y - float(s) * 0.16;
        col += c2 * exp(-(y * y) / (pxw * pxw * 1.5)) * barEnv * (1.0 - ss(0.0, ext.x * 0.6, abs(p.x)));
    }
    // Hi-hat ticks on 16ths.
    float sixteenth = u.beat * 4.0;
    float sub = floor(sixteenth);
    float tickEnv = exp(-fract(sixteenth) * 10.0) * u.high;
    float tx = (hash11(sub * 1.618) - 0.5) * 2.0 * ext.x * 0.8;
    float tick = exp(-abs(p.x - tx) / (pxw * 1.2)) * (1.0 - ss(0.0, 0.025, abs(p.y)));
    col += mix(c2, float3(1.0), 0.5) * tick * tickEnv * 0.9;
    return coverage(col * u.intensity);
}

// ---------------------------------------------------------------- Wobble (dubstep)
static float4 gen_wobble(float2 px, constant GenU& u, texture2d<float> spec) {
    float2 p = aspectP(px, u.res);
    float3 c1 = hue3(u.hue1), c2 = hue3(u.hue2);
    float rate = u.speed >= 1.5 ? 4.0 : 2.0;                 // LFO: 1/4 or 1/2 beat
    float lfo = 0.5 + 0.5 * cos(TAU * u.beat * rate);         // peak on the beat, pumping in between
    float wob = lfo * (0.45 + 1.0 * u.bass);
    float punch = exp(-u.phase * 5.0);                        // kick slam on the beat
    p += (hash22(float2(float(u.beatCount), 3.0)) - 0.5) * 0.04 * u.kick;
    p *= 1.0 - 0.12 * punch;
    float3 col = float3(0.0);
    for (int ch = 0; ch < 3; ch++) {
        float2 q = p + float2(float(ch - 1) * (0.004 + 0.012 * wob), 0.0);   // chromatic tear
        float n = fbm3(q * 2.5 + float2(u.time * 0.7, 0.0));
        q.x += sin(q.y * 9.0 + u.time * 3.0) * 0.07 * wob;
        q.y += (sin(q.x * (3.0 + 2.0 * wob) + u.beat * PI) * 0.2 + (n - 0.5) * 0.25) * wob;
        float band = q.y * 3.0;
        float id = floor(band);
        float f = fract(band) - 0.5;
        float thick = 0.08 + 0.36 * wob * (0.5 + 0.5 * sin(id * 2.3 + u.beat * PI * rate)) + 0.08 * punch;
        float d = abs(f) - thick;
        float aa = 6.0 / min(u.res.x, u.res.y);
        float body = 1.0 - ss(-aa, aa, d);
        float edge = exp(-abs(d) * 55.0);
        float3 bc = fmod(abs(id), 2.0) < 1.0 ? c1 : c2;
        float inner = saturate((thick - abs(f)) / max(thick, 1e-3));
        float3 v = bc * body * (0.25 + 0.9 * wob + 0.4 * punch) * (0.4 + 0.9 * inner * inner)
                 + bc * edge * (1.2 + punch) + float3(1.0) * edge * (wob * 0.4 + punch * 0.5);
        col[ch] = v[ch];
    }
    return opaqueC(col * u.intensity);
}

// ---------------------------------------------------------------- Glitch blocks (dubstep / riddim)
static float3 glitchLayer(float2 q, float2 ext, float seed, float density, float3 c1, float3 c2) {
    float3 col = float3(0.0);
    for (int k = 0; k < 3; k++) {
        float ks = seed * 7.31 + float(k) * 13.7;
        float gs = 3.0 + floor(hash11(ks) * 9.0);
        float2 stretch = float2(1.0 + floor(hash11(ks + 1.3) * 4.0), 1.0 + floor(hash11(ks + 2.9) * 1.5));
        float2 g = (q + ext) * gs / stretch;
        float2 id = floor(g);
        float h = hash21(id + ks);
        if (h < density) {
            float3 bc = h < density * 0.4 ? c1 : (h < density * 0.8 ? c2 : float3(0.92));
            float2 f = fract(g);
            float stripes = 0.55 + 0.45 * step(0.5, fract(f.y * (2.0 + floor(hash21(id + 3.3) * 7.0))));
            col = max(col, bc * stripes * (0.45 + 0.55 * hash21(id + 9.1)));
        }
    }
    return col;
}

static float4 gen_glitchBlocks(float2 px, constant GenU& u, texture2d<float> spec) {
    float2 p = aspectP(px, u.res);
    float2 ext = halfExt(u.res);
    float3 c1 = hue3(u.hue1), c2 = hue3(u.hue2);
    float seed = float(u.beatCount % 1024);
    float sub = floor(u.beat * 4.0);
    float rows = 34.0;
    float row = floor((p.y + ext.y) * rows);
    float tearOn = hash11(row * 3.7 + sub * 1.3) < (0.04 + 0.35 * u.high) ? 1.0 : 0.0;
    p.x += tearOn * (hash11(row + sub * 0.7) - 0.5) * 0.35;
    float dens = 0.07 + 0.3 * u.kick + 0.15 * exp(-u.phase * 4.0);
    float sh = 0.004 + 0.035 * u.kick;
    float3 col;
    col.r = glitchLayer(p + float2(sh, 0.0), ext, seed, dens, c1, c2).r;
    col.g = glitchLayer(p, ext, seed, dens, c1, c2).g;
    col.b = glitchLayer(p - float2(sh, 0.0), ext, seed, dens, c1, c2).b;
    col += c2 * tearOn * 0.12;
    col += hash21(floor(px * 0.5) + seed) * 0.035;
    col *= 0.82 + 0.18 * sin(px.y * PI * 0.5);
    return coverage(col * u.intensity);
}

// ---------------------------------------------------------------- Hex grid (drum & bass)
static float4 hexCell(float2 uv) {
    const float2 r = float2(1.0, 1.7320508);
    const float2 h = r * 0.5;
    float2 a = uv - r * floor(uv / r) - h;
    float2 b = (uv - h) - r * floor((uv - h) / r) - h;
    float2 gv = dot(a, a) < dot(b, b) ? a : b;
    return float4(gv, uv - gv);
}

static float4 gen_hexGrid(float2 px, constant GenU& u, texture2d<float> spec) {
    float2 p = aspectP(px, u.res);
    const float scale = 9.0;
    float4 hc = hexCell(p * scale);
    float2 g = abs(hc.xy);
    float d = max(dot(g, normalize(float2(1.0, 1.7320508))), g.x);   // 0 centre → 0.5 edge
    float cellR = length(hc.zw) / scale;
    float3 c1 = hue3(u.hue1), c2 = hue3(u.hue2);
    float lit = 0.0;
    float ringSpeed = 0.32 * mix(0.8, 1.4, saturate(u.speed * 0.5));
    for (int k = 0; k < 4; k++) {
        float age = float(k) + u.phase;
        float radius = age * ringSpeed;
        lit = max(lit, exp(-abs(cellR - radius) * 26.0) * exp(-age * 0.75));
    }
    float a = atan2(hc.w, hc.z);
    float sp = specAt(spec, 0.05 + 0.5 * abs(a) / PI);
    float pxs = scale / min(u.res.x, u.res.y);
    float edgeLine = exp(-(0.5 - d) / (pxs * 1.3));
    float edgeGlow = exp(-(0.5 - d) * 14.0);
    float fill = 1.0 - ss(0.40, 0.47, d);
    float3 cc = mix(c1, c2, hash21(hc.zw));
    float3 col = cc * fill * (lit * 1.3 + sp * sp * 0.15) * (0.7 + 0.3 * (1.0 - d * 2.0));
    col += mix(cc, float3(1.0), 0.35) * (edgeLine * (0.35 + 1.8 * lit + 0.3 * u.bass) + edgeGlow * (0.06 + lit * 0.8));
    col += c1 * exp(-length(p) * 10.0) * u.kick * 0.6;
    return coverage(col * u.intensity);
}

// ---------------------------------------------------------------- Voronoi (deep / chill)
static float4 gen_voronoi(float2 px, constant GenU& u, texture2d<float> spec) {
    float2 p = aspectP(px, u.res) * 3.6;
    float2 ip = floor(p), fp = fract(p);
    float md = 8.0, md2 = 8.0;
    float2 mid = float2(0.0);
    for (int y = -1; y <= 1; y++) {
        for (int x = -1; x <= 1; x++) {
            float2 gpos = float2(x, y);
            float2 o = hash22(ip + gpos);
            o = 0.5 + 0.42 * sin(u.time * 0.5 + TAU * o);
            float2 r = gpos + o - fp;
            float dd = dot(r, r);
            if (dd < md) { md2 = md; md = dd; mid = ip + gpos; }
            else if (dd < md2) { md2 = dd; }
        }
    }
    float edge = sqrt(md2) - sqrt(md);                  // ~distance to the cell border
    float3 c1 = hue3(u.hue1), c2 = hue3(u.hue2);
    float h = hash21(mid);
    float sp = specAt(spec, 0.05 + 0.6 * h);
    float3 cell = mix(c1, c2, h) * (0.06 + 0.3 * sp * sp) * (1.0 - 0.6 * sqrt(md));
    float beatCell = step(0.82, hash21(mid + float(u.beatCount % 256) * 0.13)) * exp(-u.phase * 3.0);
    cell += mix(c1, c2, h) * beatCell * 0.35;
    float pxs = 3.6 / min(u.res.x, u.res.y);
    float3 ec = mix(mix(c2, c1, h), float3(1.0), 0.3);
    float3 col = cell + ec * (exp(-edge / (pxs * 1.5)) * (0.3 + 1.0 * u.mid) + exp(-edge * 10.0) * (0.12 + 0.5 * u.mid));
    return opaqueC(col * u.intensity);
}

// ---------------------------------------------------------------- Oscilloscope (synthwave / techno)
// Value and slope of a trace at x in one pass.
static float2 oscWave(float x, float t, float idx, thread const float* amps) {
    float w = 0.0, dw = 0.0;
    for (int k = 0; k < 6; k++) {
        float fk = float(k);
        float fr = 4.0 + 7.0 * fk + idx * 1.3;
        float a = amps[k] / (1.0 + fk * 0.25);
        float c;
        float sn = sincos(x * fr + t * (2.0 + fk * 1.7) + idx * 2.1, c);
        w += a * sn;
        dw += a * fr * c;
    }
    return float2(w, dw);
}

static float4 gen_oscilloscope(float2 px, constant GenU& u, texture2d<float> spec) {
    float2 p = aspectP(px, u.res);
    float2 ext = halfExt(u.res);
    float m = min(u.res.x, u.res.y);
    float3 c1 = hue3(u.hue1), c2 = hue3(u.hue2);
    float3 col = float3(0.0);
    // Graticule
    float2 gq = abs(fract(p * 5.0 + 0.5) - 0.5) / (5.0 / m);
    col += mix(c1, c2, 0.5) * 0.05 * exp(-min(gq.x, gq.y) * 0.8);
    const int TR = 3;
    float spacing = min(0.3, ext.y * 0.55);
    float amp = 0.11 * (0.6 + 1.3 * u.kick);
    for (int i = 0; i < TR; i++) {
        float fi = float(i);
        float amps[6];
        float ampSum = 0.0;
        for (int k = 0; k < 6; k++) {
            amps[k] = specAt(spec, 0.03 + 0.13 * float(k) + 0.03 * fi) * amp;
            ampSum += amps[k];
        }
        float yOff = (fi - 1.0) * spacing;
        if (abs(p.y - yOff) > ampSum + 0.12) { continue; }      // glow is negligible this far away
        float3 tc = i == 0 ? c1 : (i == 1 ? c2 : mix(c1, c2, 0.5));
        for (int j = 0; j < 3; j++) {                          // phosphor persistence
            float tt = u.time * 1.2 - float(j) * 0.06;
            float2 w = oscWave(p.x, tt, fi, amps);
            float d = abs(p.y - yOff - w.x) / sqrt(1.0 + w.y * w.y);
            if (j > 0 && d > 0.08) { continue; }
            float core = exp(-(d * d) * m * m / 2.2);
            float glow = exp(-d * 45.0) * 0.28;
            col += mix(tc, float3(1.0), 0.45 * core) * (core * 1.4 + glow) * exp(-float(j) * 1.3);
        }
    }
    col *= 0.8 + 0.2 * sin(px.y * PI * 0.5);
    return coverage(col * u.intensity);
}

// ---------------------------------------------------------------- Synth grid (synthwave)
static float4 gen_synthGrid(float2 px, constant GenU& u, texture2d<float> spec) {
    float2 p = aspectP(px, u.res);
    float2 ext = halfExt(u.res);
    float3 c1 = hue3(u.hue1), c2 = hue3(u.hue2);
    float yh = -0.04;
    float3 col;
    if (p.y > yh) {
        float sky = saturate((p.y - yh) / (ext.y - yh));
        col = mix(c1 * 0.55, c2 * 0.08 + float3(0.02, 0.0, 0.05), pow(sky, 0.6));
        // Striped sun
        float2 sc = float2(0.0, yh + 0.2);
        float sr = 0.21;
        float sd = length(p - sc);
        float sy = (p.y - (sc.y - sr)) / (2.0 * sr);     // 0 bottom … 1 top of the sun
        float3 sunCol = mix(c1, float3(1.0, 0.85, 0.25), saturate(sy * 1.2));
        float gap = ss(0.55, 0.0, sy) * 0.55;
        float stripe = step(gap, fract(sy * 11.0 + u.time * 0.15));
        float pxs = 1.0 / min(u.res.x, u.res.y);
        float disc = 1.0 - ss(sr - pxs, sr + pxs, sd);
        col = mix(col, sunCol * (1.0 + 0.3 * u.bass), disc * stripe);
        col += sunCol * exp(-max(sd - sr, 0.0) * 9.0) * 0.25;
        float star = step(0.995, hash21(floor(px / 3.0))) * sky;
        col += star * 0.6;
    } else {
        float z = 0.35 / max(yh - p.y, 1e-3);
        float travel = u.time * 0.9 + (float(u.beatCount % 256) + easeOutCubic(u.phase * 2.0)) * 0.6;
        float2 w = float2(p.x * z * 1.2, z + travel);
        float2 fw = fwidth(w);
        float2 gl = abs(fract(w) - 0.5);
        float2 dl = 0.5 - gl;                               // distance to the nearest line
        float2 lines = float2(1.0 - ss(fw.x * 0.5, fw.x * 1.6 + 0.01, dl.x),
                              1.0 - ss(fw.y * 0.5, fw.y * 1.6 + 0.01, dl.y));
        float line = max(lines.x, lines.y);
        float fade = exp(-z * 0.11);
        col = float3(0.02, 0.0, 0.04) + c1 * line * fade * (1.3 + 0.8 * u.kick);
        col += c1 * exp(-(yh - p.y) * 18.0) * 0.5;
    }
    col += c1 * exp(-abs(p.y - yh) * 60.0) * (0.6 + 0.6 * u.bass);   // horizon glow
    return opaqueC(col * u.intensity);
}

// ---------------------------------------------------------------- Particles (hardstyle / EDM)
static float4 gen_particles(float2 px, constant GenU& u, texture2d<float> spec) {
    float2 p = aspectP(px, u.res);
    float2 ext = halfExt(u.res);
    float m = min(u.res.x, u.res.y);
    float r = length(p);
    float a = atan2(p.y, p.x);
    float reach = length(ext) * 1.05;
    float3 c1 = hue3(u.hue1), c2 = hue3(u.hue2);
    float3 col = float3(0.0);
    for (int k = 0; k < 2; k++) {
        float age = float(k) + u.phase;
        float burst = float(u.beatCount - k);
        float travel = 1.0 - exp(-age * 2.4);
        float fade = exp(-age * 1.3);
        if (r > 1.1 * travel * reach + 0.03) { continue; }   // beyond this burst's fastest particle
        for (int L = 0; L < 2; L++) {
            float S = L == 0 ? 90.0 : 131.0;
            float fa = (a + PI) / TAU * S;
            float sid = floor(fa);
            for (int ds = -1; ds <= 1; ds++) {
                float id = sid + float(ds);
                float idw = id - S * floor(id / S);
                float hs = idw * 1.7 + burst * 31.1 + float(L) * 7.0;
                float h = hash11(hs);
                if (h < 0.25) { continue; }
                float th = (id + hash11(hs + 3.3)) / S * TAU - PI;
                float spd = 0.25 + 0.85 * h * h;
                float rp = spd * travel * reach;
                float2 dir = float2(cos(th), sin(th));
                float trail = min(rp, spd * 0.35 * exp(-age * 2.0) + 0.01);
                // distance from p to the segment [dir*(rp-trail), dir*rp]
                float along = clamp(dot(p, dir), rp - trail, rp);
                float d = length(p - dir * along);
                float wpx = (1.2 + 2.2 * h) / m;
                float headW = exp(-(dot(p - dir * rp, p - dir * rp)) / (wpx * wpx * 4.0));
                float tailW = exp(-(d * d) / (wpx * wpx)) * ss(rp - trail, rp, along);
                float3 pc = mix(c1, c2, hash11(hs + 9.0));
                col += mix(pc, float3(1.0), 0.4 * headW) * (tailW * 0.9 + headW * 1.4) * fade;
            }
        }
    }
    col += mix(c1, float3(1.0), 0.5) * exp(-r * 9.0) * exp(-u.phase * 5.0) * (0.5 + u.kick);
    return coverage(col * u.intensity);
}

// ---------------------------------------------------------------- Fractal (trance / psy)
static float4 gen_fractal(float2 px, constant GenU& u, texture2d<float> spec) {
    float2 p = aspectP(px, u.res);
    float rot = u.bar * 0.03125 * TAU;
    float cr = cos(rot), sr = sin(rot);
    p = float2(cr * p.x - sr * p.y, sr * p.x + cr * p.y);
    // 6-fold mirror symmetry
    float seg = TAU / 6.0;
    float ang = atan2(p.y, p.x);
    ang = fmod(ang + TAU * 4.0, seg);
    ang = abs(ang - seg * 0.5);
    float rr = length(p) * (1.0 - 0.08 * exp(-u.phase * 4.0));
    float2 z = rr * float2(cos(ang), sin(ang)) * 0.9;
    float2 c = float2(0.62 + 0.08 * sin(u.bar * 0.19), 0.48 + 0.07 * cos(u.bar * 0.13 + 1.0));
    float trapA = 1e3, trapB = 1e3;
    float acc = 0.0;
    for (int i = 0; i < 9; i++) {
        z = abs(z) / max(dot(z, z), 1e-3) - c;
        trapA = min(trapA, abs(z.y));
        trapB = min(trapB, length(z - float2(0.25, 0.0)));
        acc += exp(-length(z) * 1.2);
    }
    float3 c1 = hue3(u.hue1), c2 = hue3(u.hue2);
    float l1 = exp(-trapA * 14.0);
    float l2 = exp(-trapB * 5.0);
    float3 col = c1 * l1 * 0.85 + c2 * pow(l2, 1.5) * 0.75 + mix(c1, c2, 0.5) * acc * 0.02;
    col += float3(1.0) * pow(l1 * l2, 3.0) * (0.35 + 0.6 * u.high);
    col *= ss(0.0, 0.5, rr) * 0.6 + 0.4;
    col *= 0.75 + 0.35 * exp(-u.phase * 3.0) + 0.2 * u.kick;
    return opaqueC(col * u.intensity);
}

// ---------------------------------------------------------------- Prism (deep / melodic)
static float prismRays(float a, float r, float t) {
    float n = fbm3(float2(a * 2.2, t * 0.15));
    float rays = pow(0.5 + 0.5 * sin(a * 9.0 + n * 5.0 + t * 0.3), 5.0);
    rays += 0.6 * pow(0.5 + 0.5 * sin(a * 23.0 - n * 7.0 - t * 0.2), 12.0);
    return rays * exp(-r * 1.1) * (0.4 + n);
}

static float4 gen_prism(float2 px, constant GenU& u, texture2d<float> spec) {
    float2 p = aspectP(px, u.res);
    float t = u.time;
    float orbit = u.bar * 0.0625 * TAU;
    float2 src = 0.12 * float2(cos(orbit), sin(orbit));
    float2 q = p - src;
    float r = length(q);
    float a = atan2(q.y, q.x) + t * 0.05;
    // Chromatic dispersion: each channel sees a slightly different angle.
    float disp = 0.018 + 0.03 * u.mid;
    float3 rays = float3(prismRays(a, r, t), prismRays(a * (1.0 + disp) + disp, r, t),
                         prismRays(a * (1.0 + 2.0 * disp) + 2.0 * disp, r, t));
    float3 c1 = hue3(u.hue1), c2 = hue3(u.hue2);
    float3 tint = mix(c1, c2, 0.5 + 0.5 * sin(a * 2.0 + t * 0.1));
    float3 col = (rays * 0.6 + rays * tint * 0.9) * (0.7 + 0.6 * u.kick + 0.3 * exp(-u.phase * 3.0));
    // Rotating triangular prism at the source.
    float pr = -u.bar * 0.125 * TAU;
    float2 tq = float2(cos(pr) * q.x - sin(pr) * q.y, sin(pr) * q.x + cos(pr) * q.y) / 0.11;
    const float k = 1.7320508;
    tq.x = abs(tq.x) - 1.0;
    tq.y = tq.y + 1.0 / k;
    if (tq.x + k * tq.y > 0.0) { tq = float2(tq.x - k * tq.y, -k * tq.x - tq.y) / 2.0; }
    tq.x -= clamp(tq.x, -2.0, 0.0);
    float sd = -length(tq) * sign(tq.y) * 0.11;
    float pxs = 1.0 / min(u.res.x, u.res.y);
    col += float3(1.0) * exp(-abs(sd) / (pxs * 1.4)) * 0.9;
    col += mix(c1, c2, 0.5) * exp(-abs(sd) * 40.0) * 0.4;
    col += tint * (1.0 - ss(-pxs, pxs, sd)) * 0.18;
    col += mix(float3(1.0), c1, 0.4) * exp(-r * 14.0) * 0.6;
    return opaqueC(col * u.intensity);
}
"""#
}
