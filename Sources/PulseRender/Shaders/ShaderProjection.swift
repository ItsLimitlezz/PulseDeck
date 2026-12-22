// Projection mapping: warped, masked and edge-blended surfaces, and the alignment lines on top. The maths mirrors
// `SurfaceWarp`, `MappingMask.visibility` and `EdgeBlend` in PulseCore.

extension ShaderSource {
    static let projection = #"""
struct SurfaceV {
    float4 position [[position]];
    float2 uv;          // on the surface's picture, perspective-correct
};

static inline float4 surfaceClip(float3 p) { return float4(2.0 * p.x - p.z, p.z - 2.0 * p.y, 0.0, p.z); }

// Two triangles per grid piece. grid = (x, y, u, v) per point, row by row.
vertex SurfaceV surface_vertex(uint vid [[vertex_id]], constant SurfaceU& u [[buffer(0)]],
                               constant float4* grid [[buffer(1)]]) {
    uint piece = vid / 6, k = vid % 6, columns = uint(u.columns);
    uint x = piece % columns + ((k == 1 || k == 3 || k == 4) ? 1 : 0);
    uint y = piece / columns + ((k == 2 || k == 4 || k == 5) ? 1 : 0);
    float4 g = grid[y * (columns + 1) + x];
    float3 p = float3(g.xy, 1.0);
    SurfaceV o;
    o.position = surfaceClip(float3(dot(u.r0.xyz, p), dot(u.r1.xyz, p), dot(u.r2.xyz, p)));
    o.uv = g.zw;
    return o;
}

// EdgeBlend.ramp: ramp(x) + ramp(1 - x) = 1.
static inline float surfaceRamp(float x, float curve) {
    float t = saturate(x);
    return t < 0.5 ? 0.5 * powr(2.0 * t, curve) : 1.0 - 0.5 * powr(2.0 * (1.0 - t), curve);
}

static inline float surfaceSide(float d, float width, float curve) {
    return width > 0.0 ? surfaceRamp(d / width, curve) : 1.0;
}

static inline float surfaceLine(float d, float w) { return saturate(w * 0.5 - d + 0.5); }

// Distance to a closed outline, negative inside (even-odd).
static inline float surfaceOutline(float2 p, float2 k, constant float2* pts, int n) {
    float d = 1e9;
    bool inside = false;
    for (int i = 0, j = n - 1; i < n; j = i, i++) {
        float2 a = pts[i] * k, b = pts[j] * k, e = b - a, w = p - a;
        float2 q = w - e * saturate(dot(w, e) / max(dot(e, e), 1e-12));
        d = min(d, dot(q, q));
        if ((a.y > p.y) != (b.y > p.y) && p.x < (b.x - a.x) * (p.y - a.y) / (b.y - a.y) + a.x) { inside = !inside; }
    }
    return (inside ? -1.0 : 1.0) * sqrt(d);
}

fragment float4 surface_frag(SurfaceV in [[stage_in]], constant SurfaceU& u [[buffer(0)]],
                             constant MaskU* masks [[buffer(1)]], constant float2* points [[buffer(2)]],
                             texture2d<float> source [[texture(0)]]) {
    float2 uv = saturate(in.uv);
    float2 dx = dfdx(in.uv), dy = dfdy(in.uv);
    float2 per = max(float2(length(float2(dx.x, dy.x)), length(float2(dx.y, dy.y))), float2(1e-7));    // picture per pixel

    // Smooth outer edge, only where it does not run along the pixels.
    float2 e = min(uv, 1.0 - uv) / per;
    float alpha = saturate(min(e.x, e.y) + 0.5);

    if (u.maskCount > 0) {
        float2 k = u.proportions, p = uv * k;
        float pixel = max(length(dx * k), length(dy * k));
        float a = masks[0].mode == 0 ? 0.0 : 1.0;
        for (int i = 0; i < u.maskCount; i++) {
            float d = surfaceOutline(p, k, points + masks[i].start, masks[i].count);
            float x = saturate(0.5 - d / max(max(masks[i].softness, pixel), 1e-6));
            float s = x * x * (3.0 - 2.0 * x);
            a = masks[i].mode == 0 ? max(a, s) : min(a, 1.0 - s);
        }
        alpha *= a;
    }

    float3 c;
    if (u.helper == 0) {
        float2 s = u.crop.xy + uv * u.crop.zw;
        float2 sx = dx * u.crop.zw, sy = dy * u.crop.zw;
        // Never blend in pixels from outside the crop.
        float2 lo = u.crop.xy + 0.5 / u.size, hi = max(lo, u.crop.xy + u.crop.zw - 0.5 / u.size);
        if (max(length(sx * u.size), length(sy * u.size)) > 1.25) {
            c = 0.25 * (source.sample(linClamp, clamp(s + 0.25 * sx + 0.25 * sy, lo, hi), level(0.0)).rgb
                      + source.sample(linClamp, clamp(s - 0.25 * sx + 0.25 * sy, lo, hi), level(0.0)).rgb
                      + source.sample(linClamp, clamp(s + 0.25 * sx - 0.25 * sy, lo, hi), level(0.0)).rgb
                      + source.sample(linClamp, clamp(s - 0.25 * sx - 0.25 * sy, lo, hi), level(0.0)).rgb);
        } else {
            c = source.sample(linClamp, clamp(s, lo, hi), level(0.0)).rgb;
        }
    } else {
        c = float3(u.helper == 2 ? 0.5 : 0.0);
    }

    if (any(u.blend > 0.0)) {
        float4 d = float4(uv.x, 1.0 - uv.x, uv.y, 1.0 - uv.y);
        bool inX = d.x < u.blend.x || d.y < u.blend.y, inY = d.z < u.blend.z || d.w < u.blend.w;
        if (u.helper == 1) {
            // Both ends of every overlap plus a ladder between them, on a dark ground.
            float3 lead = (u.magenta != 0 ? float3(255.0, 0.0, 184.0) : float3(57.0, 231.0, 255.0)) / 255.0;
            float4 dist = min(d, abs(d - u.blend)) / per.xxyy;
            float w = max(2.0, 0.004 / min(per.x, per.y));
            float line = 0.0;
            for (int i = 0; i < 4; i++) { if (u.blend[i] > 0.0) { line = max(line, surfaceLine(dist[i], w)); } }
            float2 rung = abs(uv * 10.0 - round(uv * 10.0)) / 10.0 / per;
            if (inX) { line = max(line, surfaceLine(rung.y, w * 0.5)); }
            if (inY) { line = max(line, surfaceLine(rung.x, w * 0.5)); }
            return float4(mix(float3(inX || inY ? 0.12 : 0.04), lead, line), alpha);
        }
        float light = surfaceSide(d.x, u.blend.x, u.curve) * surfaceSide(d.y, u.blend.y, u.curve)
                    * surfaceSide(d.z, u.blend.z, u.curve) * surfaceSide(d.w, u.blend.w, u.curve);
        c *= powr(light, 1.0 / u.gamma);
        if (u.black > 0.0) {
            float n = (any(u.blend.xy > 0.0) ? 2.0 : 1.0) * (any(u.blend.zw > 0.0) ? 2.0 : 1.0);
            float here = (inX ? 2.0 : 1.0) * (inY ? 2.0 : 1.0);
            float add = powr(u.black, u.gamma) * max(n - here, 0.0);        // in light
            c = powr(add + (1.0 - add) * powr(max(c, float3(0.0)), float3(u.gamma)), float3(1.0 / u.gamma));
        }
    }
    return float4(c, alpha);
}

struct AidOut {
    float4 position [[position]];
    float4 color [[flat]];
};

vertex AidOut aid_vertex(uint vid [[vertex_id]], constant AidV* v [[buffer(0)]]) {
    AidOut o;
    o.position = surfaceClip(float3(v[vid].position.xy, 1.0));
    o.color = v[vid].color;
    return o;
}

fragment float4 aid_frag(AidOut in [[stage_in]]) { return in.color; }
"""#
}
