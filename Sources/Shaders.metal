// Smoke & Mirrors: Metal shaders, compiled at runtime.
// Override without rebuilding: copy this file to
//   ~/Library/Application Support/SmokeMirrors/Shaders.metal
// and edit it; it is loaded instead of the bundled copy on next start.
//
// Two scenes, crossfaded by u.sceneMix (0 = Smoke & Mirrors, 1 = Stargate):
//   fscene: feedback buffer: the smoke scene's light trails, or the slit-scan corridor
//   fpost:  drawn fresh every frame: smoke + shockwave, or the slit glow; then grading

#include <metal_stdlib>
using namespace metal;

struct U {
    float time, dt, resX, resY;
    float bass, mid, high, level;
    float beat, sinceBeat, segments, rot;
    float fbRot, zoom, decay, flash;
    float hue, fade, mirror, present;
    float sceneMix, travel, sgVariant, pad;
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

// ================================================================ scene 1: Smoke & Mirrors

// Light emitted into the trail buffer: mirrored spectrum rays and glints.
static float3 smokeEmission(float2 p, constant U &u, constant float *spec) {
    float r = length(p);
    float t = u.time;
    Kal k = kaleido(p, u);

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
    return emiss;
}

// Everything drawn fresh on top of the trails: smoke, shockwave, seams, flash.
static float3 smokeComposite(float2 p, float3 trailsAndBloom, constant U &u) {
    float r = length(p);
    float t = u.time;
    Kal k = kaleido(p, u);
    float3 accent = accentColor(u.hue);

    // smoke: domain-warped fbm in mirrored space; thin tendrils + soft body, lit red from the centre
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

    float R0 = ringR0(u);
    float3 col = kBlack + kWine * 0.10 * smoothstep(1.0, 0.0, r);
    col += smoke;
    col += trailsAndBloom;

    // polygon shockwave on each kick (the N-gon matches the mirror count)
    float rw = R0 + u.sinceBeat * 0.9;
    float sd = abs(k.kp.x - rw);
    float sw = (exp(-sd * 180.0) + 0.25 * exp(-sd * 25.0)) * exp(-u.sinceBeat * 3.2);
    col += mix(accent, kSilver, 0.35) * sw * 0.9;

    // silver mirror seams
    float seamD = r * (0.5 * k.seg - k.ka);
    col += kSilver * exp(-seamD * 700.0) * (0.02 + 0.10 * u.high) * smoothstep(R0, R0 + 0.2, r);

    // section-change flash
    col += accent * u.flash * 0.18 * smoothstep(1.1, 0.0, r);
    return col;
}

// ================================================================ scene 2: Stargate (slit-scan corridor)

static inline float3 sgPal(float t) {
    float3 c = 0.5 + 0.5 * cos(6.2831853 * (t + float3(0.0, 0.33, 0.67)));
    return c * c * 1.3;                                       // squared: deeper, more saturated
}

// Orientation: variants 1 and 3 turn the slit vertical (walls left and right).
static inline float2 slitSpace(float2 p, constant U &u) {
    return (int(u.sgVariant + 0.5) & 1) ? float2(p.y, p.x) : p;
}

// Two planes of light rushing out of a slit at the centre.
// q.y is the distance from the slit: depth z = 0.5 / |q.y|, and the planes scroll by u.travel.
static float3 stargate(float2 p, constant U &u, constant float *spec) {
    bool terrain = (int(u.sgVariant + 0.5) & 2) != 0;
    float2 q = slitSpace(p, u);
    float a = abs(q.y);
    float side = q.y >= 0.0 ? 1.0 : -1.0;
    float z = 0.5 / max(a, 0.002);
    float x = q.x * z;
    float zz = z + u.travel;
    float3 c;
    if (!terrain) {
        // many thin lanes of streaming light on black; lane brightness follows the spectrum
        // (bass near the middle, highs toward the outside)
        float lx = x * 9.0;
        float li = floor(lx), lf = lx - li;
        float sv = spec[int(min(abs(li + 0.5) / 40.0, 1.0) * 63.0)];
        float streak = smoothstep(0.45, 0.95, vnoise(float2(li * 3.7 + side * 9.1, zz * 0.5)));
        float core = exp(-abs(lf - 0.5) * 9.0);
        float fil = pow(vnoise(float2(x * 40.0, zz * 0.15)), 6.0);
        float3 tint = sgPal(li * 0.031 + zz * 0.01 + u.hue + side * 0.3);
        c = tint * (core * streak * (0.2 + 1.8 * sv) + fil * (0.3 + 1.5 * u.high));
        c += sgPal(u.hue + side * 0.3 + 0.5) * 0.025;                       // faint haze on the planes
    } else {
        // false-colour landscape: posterised height bands, black valleys, glowing contour lines
        float hgt = fbm(float2(x * 1.1, zz * 0.9) + float2(0.0, side * 7.3), 5);
        float k = 6.0 + 4.0 * u.bass;
        float poster = floor(hgt * k) / k;
        float contour = smoothstep(0.44, 0.5, abs(fract(hgt * k) - 0.5));
        float land = smoothstep(0.32, 0.55, hgt);
        c = sgPal(poster * 1.5 + u.hue + side * 0.2) * land * (0.12 + 0.3 * u.level)
          + sgPal(u.hue + poster + 0.5) * contour * land * (0.25 + 1.2 * u.high + 0.5 * u.bass);
    }
    // far away the pattern would alias: melt it into its average colour
    float3 avg = sgPal(u.hue + side * 0.3) * 0.06;
    c = mix(avg, c, smoothstep(45.0, 10.0, z));
    // each kick: a gate of light leaves the slit and rushes past you
    float zr = 1.0 + 40.0 * exp(-u.sinceBeat * 2.2);
    c += float3(1.0, 0.93, 0.85) * exp(-abs(z - zr) / zr * 18.0) * exp(-u.sinceBeat * 1.2) * 0.8;
    c *= smoothstep(0.0, 0.012, a);                          // swallow the vanishing line
    return c;
}

// ================================================================ pass 1: feedback buffer
fragment float4 fscene(VOut in [[stage_in]],
                       constant U &u [[buffer(0)]],
                       constant float *spec [[buffer(1)]],
                       texture2d<float> prev [[texture(0)]]) {
    constexpr sampler ls(address::clamp_to_zero, filter::linear);
    float aspect = u.resX / u.resY;
    float2 p = screenP(in.uv, u);
    float t = u.time;
    float m = u.sceneMix;

    // previous frame: zoomed outward, twisted, a little turbulent; smoke trails cool toward mauve
    float2 q = p * u.zoom;
    float cs = cos(u.fbRot), sn = sin(u.fbRot);
    q = float2(cs * q.x - sn * q.y, sn * q.x + cs * q.y);
    float2 turb = float2(vnoise(p * 4.0 + float2(t * 0.3, 0.0)),
                         vnoise(p * 4.0 + float2(7.3, -t * 0.3))) - 0.5;
    q += turb * (0.002 + 0.005 * u.high + 0.004 * u.beat) * (1.0 - m);
    q.y -= 0.0005 * (1.0 - m);                                // heat rises (smoke only)
    float3 fb = prev.sample(ls, float2(q.x / aspect + 0.5, 0.5 - q.y)).rgb;
    float fl = dot(fb, float3(0.299, 0.587, 0.114));
    fb = mix(fb, fl * float3(0.75, 0.55, 0.70), 0.03 * (1.0 - m));
    fb *= u.decay;

    float3 a = fb, b = fb;
    if (m < 0.999) a = fb + smokeEmission(p, u, spec) * 0.18;
    if (m > 0.001) b = fb * 0.6 + stargate(p, u, spec) * 0.45;
    return float4(min(mix(a, b, m), float3(6.0)), 1.0);
}

// ================================================================ pass 2: composite + grade
fragment float4 fpost(VOut in [[stage_in]],
                      constant U &u [[buffer(0)]],
                      texture2d<float> src [[texture(0)]]) {
    constexpr sampler ls(address::clamp_to_edge, filter::linear);
    float2 uv = in.uv;
    if (u.mirror > 0.5) uv.x = 1.0 - uv.x;
    float2 d = uv - 0.5;
    float2 p = screenP(uv, u);
    float m = u.sceneMix;

    // trails with beat-kicked chromatic aberration + bloom (shared by both scenes)
    float ca = mix(0.004 + 0.012 * u.beat + 0.004 * u.high, 0.006 + 0.02 * u.beat + 0.006 * u.high, m);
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

    float3 a = float3(0.0), b = float3(0.0);
    if (m < 0.999) a = smokeComposite(p, trails + bloom * (0.06 + 0.05 * u.beat), u);
    if (m > 0.001) {
        // the slit itself: a hot line of light where the two planes meet
        float s = abs(slitSpace(p, u).y);
        float3 slitCol = sgPal(u.hue + 0.15) + 0.25;
        b = trails + bloom * (0.08 + 0.06 * u.beat)
          + slitCol * exp(-s * 260.0) * (0.25 + 0.9 * u.level + 0.8 * u.beat)
          + float3(1.0) * exp(-s * 1400.0) * (0.5 + 0.5 * u.level)
          + sgPal(u.hue + 0.5) * u.flash * 0.15;
    }
    float3 col = mix(a, b, m);

    // grade: ACES-ish tonemap, vignette, grain, gamma, fade-in
    col = saturate((col * (2.51 * col + 0.03)) / (col * (2.43 * col + 0.59) + 0.14));
    col *= 1.0 - 0.65 * smoothstep(0.25, 0.85, length(d) * 1.2);
    float gr = hash21(in.pos.xy + float2(fract(u.time * 7.13) * 1000.0, 0.0)) - 0.5;
    col += gr * 0.025 * (0.3 + col);
    col = pow(max(col, 0.0), float3(1.0 / 2.2));
    col *= u.fade;
    return float4(col, 1.0);
}
