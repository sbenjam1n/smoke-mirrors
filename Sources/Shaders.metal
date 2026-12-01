// Smoke & Mirrors: Metal shaders, compiled at runtime.
// Override without rebuilding: copy this file to
//   ~/Library/Application Support/SmokeMirrors/Shaders.metal
// and edit it; it is loaded instead of the bundled copy on next start.
//
// Two passes:
//   fscene: feedback buffer; only light trails live here (spectrum rays, glints, beat glow)
//   fpost:  drawn fresh every frame on top of the trails: smoke, shockwave, the cherry, grading

#include <metal_stdlib>
using namespace metal;

struct U {
    float time, dt, resX, resY;
    float bass, mid, high, level;
    float beat, sinceBeat, segments, rot;
    float fbRot, zoom, decay, flash;
    float hue, fade, mirror, present;
};

struct VOut {
    float4 pos [[position]];
    float2 uv;
};

constant float3 kBlack  = float3(0.006, 0.002, 0.005);
constant float3 kWine   = float3(0.20, 0.008, 0.045);
constant float3 kCherry = float3(0.86, 0.015, 0.09);
constant float3 kHot    = float3(1.00, 0.05, 0.22);
constant float3 kAmber  = float3(1.00, 0.45, 0.10);
constant float3 kSilver = float3(0.80, 0.82, 0.90);
constant float3 kSmoke  = float3(0.42, 0.40, 0.47);

vertex VOut vmain(uint vid [[vertex_id]]) {
    float2 p = float2(float((vid << 1) & 2), float(vid & 2));
    VOut o;
    o.pos = float4(p * 2.0 - 1.0, 0.0, 1.0);
    o.uv = float2(p.x, 1.0 - p.y);
    return o;
}

// ---------------------------------------------------------------- helpers
static inline float hash21(float2 p) {
    uint2 q = as_type<uint2>(int2(floor(p)));
    q *= uint2(1597334673u, 3812015801u);
    uint n = (q.x ^ q.y) * 1597334673u;
    return float(n) * 2.3283064e-10;
}

static inline float vnoise(float2 p) {
    float2 i = floor(p);
    float2 f = p - i;
    float2 u = f * f * (3.0 - 2.0 * f);
    float a = hash21(i);
    float b = hash21(i + float2(1.0, 0.0));
    float c = hash21(i + float2(0.0, 1.0));
    float d = hash21(i + float2(1.0, 1.0));
    return mix(mix(a, b, u.x), mix(c, d, u.x), u.y);
}

static inline float fbm(float2 p, int oct) {
    float s = 0.0, a = 0.5;
    const float2x2 m = float2x2(float2(1.6, 1.2), float2(-1.2, 1.6));
    for (int i = 0; i < oct; i++) {
        s += a * vnoise(p);
        p = m * p + float2(3.1, 1.7);
        a *= 0.5;
    }
    return s;
}

static inline float3 accentColor(float hue) {
    return mix(kHot, kAmber, 0.5 + 0.5 * sin(hue * 6.2831853));
}

static inline float3 specColor(float x, float hue) {
    float3 c = mix(kCherry, accentColor(hue), smoothstep(0.15, 0.6, x));
    return mix(c, kSilver, smoothstep(0.65, 1.0, x));
}

static inline float2 screenP(float2 uv, constant U &u) {
    return float2((uv.x - 0.5) * (u.resX / u.resY), 0.5 - uv.y);   // y up, height = 1
}

struct Kal { float2 kp; float fi; float ka; float seg; };

// Fold the plane into N mirrored wedges (the mirrors).
static inline Kal kaleido(float2 p, constant U &u) {
    Kal k;
    float N = max(u.segments, 2.0);
    k.seg = 2.0 * M_PI_F / N;
    float a = atan2(p.y, p.x) + u.rot;
    float ka = a - k.seg * floor(a / k.seg);
    k.ka = abs(ka - 0.5 * k.seg);                  // [0, seg/2]
    k.kp = length(p) * float2(cos(k.ka), sin(k.ka));
    k.fi = k.ka / (0.5 * k.seg);                   // 0 = wedge centre, 1 = mirror seam
    return k;
}

static inline float breathe(constant U &u) { return 0.004 * sin(u.time * 1.3); }
static inline float ringR0(constant U &u) { return 0.15 + 0.035 * u.bass + 0.04 * u.beat + breathe(u); }
static inline float cherryR(constant U &u) { return 0.068 + 0.018 * u.bass + 0.03 * u.beat + breathe(u); }

// ---------------------------------------------------------------- pass 1: light trails (feedback)
fragment float4 fscene(VOut in [[stage_in]],
                       constant U &u [[buffer(0)]],
                       constant float *spec [[buffer(1)]],
                       texture2d<float> prev [[texture(0)]]) {
    constexpr sampler ls(address::clamp_to_zero, filter::linear);
    float aspect = u.resX / u.resY;
    float2 p = screenP(in.uv, u);
    float r = length(p);
    float t = u.time;

    // previous frame: zoomed outward, twisted, a little turbulent; trails cool toward smoky mauve
    float2 q = p * u.zoom;
    float cs = cos(u.fbRot), sn = sin(u.fbRot);
    q = float2(cs * q.x - sn * q.y, sn * q.x + cs * q.y);
    float2 turb = float2(vnoise(p * 4.0 + float2(t * 0.3, 0.0)),
                         vnoise(p * 4.0 + float2(7.3, -t * 0.3))) - 0.5;
    q += turb * (0.002 + 0.005 * u.high + 0.004 * u.beat);
    q.y -= 0.0005;                                  // heat rises
    float3 fb = prev.sample(ls, float2(q.x / aspect + 0.5, 0.5 - q.y)).rgb;
    float fl = dot(fb, float3(0.299, 0.587, 0.114));
    fb = mix(fb, fl * float3(0.75, 0.55, 0.70), 0.03);
    fb *= u.decay;

    Kal k = kaleido(p, u);

    // spectrum rays, mirrored into every wedge
    float N = max(u.segments, 2.0);
    float NB = floor(clamp(100.0 / N, 6.0, 16.0));
    float bi = min(floor(k.fi * NB), NB - 1.0);
    float bf = fract(k.fi * NB);
    float si = (bi + 0.5) / NB * 63.0;
    int i0 = int(si);
    float sv = mix(spec[i0], spec[min(i0 + 1, 63)], si - float(i0));
    float R0 = ringR0(u);
    float L = 0.012 + 0.36 * sv * (0.6 + 0.4 * u.level);
    float barMask = smoothstep(0.08, 0.22, bf) * smoothstep(0.92, 0.78, bf);
    float radial = smoothstep(R0, R0 + 0.01, r) * (1.0 - smoothstep(R0 + L - 0.006, R0 + L + 0.006, r));
    float along = saturate((r - R0) / max(L, 1e-3));
    float3 rayCol = specColor(k.fi, u.hue);
    float3 emiss = rayCol * barMask * radial * mix(1.0, 0.3, along) * (0.35 + 0.7 * sv);
    emiss += rayCol * barMask * exp(-abs(r - (R0 + L)) * 260.0) * 1.2 * sv;

    // glints on the highs
    float2 g = k.kp * 26.0;
    float2 gf = fract(g) - 0.5;
    float h = hash21(floor(g) + 11.0);
    float tw = fract(h * 13.7 + t * (0.4 + h));
    float spk = step(0.9, h) * exp(-dot(gf, gf) * 40.0) * pow(sin(tw * M_PI_F), 12.0);
    emiss += kSilver * spk * (0.05 + 1.4 * u.high) * smoothstep(R0 + 0.02, R0 + 0.2, r);

    // the cherry bleeds a little red light into the trails on each kick
    float rc = cherryR(u);
    emiss += kCherry * exp(-abs(r - rc * 1.15) * 60.0) * 0.5 * u.beat;

    float3 col = fb + emiss * 0.18;
    return float4(min(col, float3(6.0)), 1.0);
}

// ---------------------------------------------------------------- pass 2: smoke, shockwave, cherry, grade
fragment float4 fpost(VOut in [[stage_in]],
                      constant U &u [[buffer(0)]],
                      texture2d<float> src [[texture(0)]]) {
    constexpr sampler ls(address::clamp_to_edge, filter::linear);
    float2 uv = in.uv;
    if (u.mirror > 0.5) uv.x = 1.0 - uv.x;
    float2 d = uv - 0.5;
    float2 p = screenP(uv, u);
    float r = length(p);
    float t = u.time;
    Kal k = kaleido(p, u);
    float3 accent = accentColor(u.hue);

    // --- smoke: domain-warped fbm in mirrored space; thin tendrils + soft body, lit by the cherry
    float2 sp = k.kp * 2.2;
    float tt = t * 0.06;
    float2 w1 = float2(fbm(sp + float2(0.0, tt * 2.0), 4),
                       fbm(sp + float2(5.2, 1.3) - tt * 1.5, 4));
    float f = fbm(sp + 2.2 * w1 + float2(tt, -tt) + u.bass * 0.3, 5);
    float body = smoothstep(0.48, 0.85, f);
    float tendril = pow(saturate(1.0 - abs(f * 2.0 - 1.0) * 1.6), 6.0);
    float light = exp(-r * 2.4) * (0.6 + 1.4 * u.bass + 1.0 * u.beat);
    float3 smokeTint = mix(kSmoke, kCherry * 1.4, saturate(light * 0.9));
    smokeTint = mix(smokeTint, kSilver, smoothstep(0.7, 0.95, f) * u.high);
    float3 smoke = smokeTint * (0.18 * body + 0.55 * tendril) * (0.22 + 0.9 * light + 0.35 * u.level);
    smoke *= smoothstep(1.4, 0.12, r);

    // --- light trails from the feedback buffer, with beat-kicked chromatic aberration + bloom
    float ca = 0.004 + 0.012 * u.beat + 0.004 * u.high;
    float3 trails;
    trails.r = src.sample(ls, uv - d * ca).r;
    trails.g = src.sample(ls, uv).g;
    trails.b = src.sample(ls, uv + d * ca).b;
    float2 px = 1.0 / float2(u.resX, u.resY);
    float3 bloom = float3(0.0);
    for (int i = 0; i < 8; i++) {
        float an = float(i) * 0.7853982 + 0.39;
        float2 o = float2(cos(an), sin(an));
        bloom += max(src.sample(ls, uv + o * px * 7.0).rgb - 0.35, 0.0);
        bloom += max(src.sample(ls, uv + o * px * 18.0).rgb - 0.35, 0.0) * 0.7;
    }

    // dark moat between the cherry and the spectrum ring so the cherry pops
    float R0 = ringR0(u);
    float rc = cherryR(u);
    float moat = mix(0.2, 1.0, smoothstep(rc * 1.1, R0 + 0.03, r));

    float3 col = kBlack + kWine * 0.10 * smoothstep(1.0, 0.0, r);
    col += smoke;
    col += (trails + bloom * (0.06 + 0.05 * u.beat)) * moat;

    // --- polygon shockwave on each kick (the N-gon matches the mirror count)
    float rw = R0 + u.sinceBeat * 0.9;
    float sd = abs(k.kp.x - rw);
    float sw = (exp(-sd * 180.0) + 0.25 * exp(-sd * 25.0)) * exp(-u.sinceBeat * 3.2);
    col += mix(accent, kSilver, 0.35) * sw * 0.9;

    // --- silver mirror seams
    float seamD = r * (0.5 * k.seg - k.ka);
    col += kSilver * exp(-seamD * 700.0) * (0.02 + 0.10 * u.high) * smoothstep(R0, R0 + 0.2, r);

    // --- section-change flash
    col += accent * u.flash * 0.18 * smoothstep(1.1, 0.0, r);

    // --- the maraschino: stem, then glossy cherry, then its glow
    float2 sc = float2(1.55, 0.88) * rc;
    float sR = 1.55 * rc;
    float2 sv2 = p - sc;
    float sAng = atan2(sv2.y, sv2.x);
    float salong = saturate((M_PI_F - sAng) / (M_PI_F - 2.05));
    float sWidth = rc * mix(0.075, 0.045, salong);
    float stemMask = step(2.05, sAng) * (1.0 - smoothstep(sWidth * 0.6, sWidth, abs(length(sv2) - sR)));
    float3 stemCol = mix(float3(0.16, 0.08, 0.03), float3(0.30, 0.22, 0.07), salong);
    col = mix(col, stemCol, stemMask);

    float2 cp = p / rc;
    float cr = length(cp);
    float aa = 2.0 / (u.resY * rc);
    float cMask = 1.0 - smoothstep(1.0 - aa, 1.0, cr);
    if (cr < 1.0) {
        float3 n = float3(cp, sqrt(max(1.0 - cr * cr, 0.0)));
        float3 Ld = normalize(float3(-0.45, 0.55, 0.7));
        float diff = max(dot(n, Ld), 0.0);
        float3 H = normalize(Ld + float3(0.0, 0.0, 1.0));
        float specl = pow(max(dot(n, H), 0.0), 70.0);
        float rim = pow(1.0 - n.z, 3.0);
        // reflection of the scene in the cherry: a tiny mirror ball
        float env = smoothstep(0.2, 0.9, n.y) * (0.15 + 0.6 * u.high);
        float3 cherry = kCherry * (0.12 + 0.9 * diff)
                      + float3(1.0, 0.92, 0.95) * specl * 1.8
                      + accent * rim * (0.25 + 1.2 * u.beat)
                      + kSilver * env * 0.25;
        col = mix(col, cherry, cMask);
    }
    col += kCherry * exp(-max(cr - 1.0, 0.0) * 4.0) * (1.0 - cMask) * (0.05 + 0.25 * u.beat + 0.1 * u.bass);

    // --- grade: ACES-ish tonemap, vignette, grain, gamma, fade-in
    col = saturate((col * (2.51 * col + 0.03)) / (col * (2.43 * col + 0.59) + 0.14));
    col *= 1.0 - 0.65 * smoothstep(0.25, 0.85, length(d) * 1.2);
    float gr = hash21(in.pos.xy + float2(fract(u.time * 7.13) * 1000.0, 0.0)) - 0.5;
    col += gr * 0.025 * (0.3 + col);
    col = pow(max(col, 0.0), float3(1.0 / 2.2));
    col *= u.fade;
    return float4(col, 1.0);
}
