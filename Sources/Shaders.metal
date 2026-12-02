// Smoke & Mirrors: Metal shaders, compiled at runtime.
// Override without rebuilding: copy this file to
//   ~/Library/Application Support/SmokeMirrors/Shaders.metal
// and edit it; it is loaded instead of the bundled copy on next start.
//
// A "journey" of chapters, two at a time while they crossfade (A -> B by u.mix):
//   0 Smoke & Mirrors   the original: kaleidoscopic smoke, spectrum rays, polygon shockwaves
//   1 Star Gate         slit-scan corridor; artwork types after the film's (op art, moire, circuits, ...)
//   2 Cloud Tank        ink-in-water nebulae advected by curl noise, stars, flares; optional Jewels
//   3 Landscapes        false-colour aerial flyover with optical-printer style colour plates
//   4 Alignment         prelude: a gas giant and its moons drifting into line, a gate opening
//   5 Feedback          Hydra-inspired patches: the last frame modulates its own sampling
//   6 Trinity           after Twin Peaks: The Return, Part 8: an endless push into a monochrome atomic cloud,
//                       embers, a vortex inside, darkness, then a golden orb
//   7 The Void          after Enter the Void: neon fractal "underwater life" on black, bokeh city lights, a light
//   8 Phosphenes        Kluver form constants via the Bressloff-Cowan retino-cortical map, breathing and drifting
//   9 Rail              an original rhythm-runner (after Thumper's mood): chrome track, hoops, kick bars, void
// Flashes stay at beat rate (~2 Hz) and moderate: nothing strobes in the photosensitive range.
//
// Listening (see PLAN.md): u.tension rises through a build (inward pull, colour drains, vignette tightens) and
// u.release pulses once on the drop (colour floods back, bloom). u.calm slows time in breakdowns (on the CPU).
// u.hue follows the key around the circle of fifths. spec[64 + i] is band i's stereo pan, so the left of the
// screen can hear the left channel. u.melt < 1: the session opened on the desktop (texture 1), now melting.
//
// Feedback operators (any chapter can dial them in; ideas from Hydra's modulate / modulateRotate /
// modulateScale / modulateHue / colorama / posterize / diff, reimplemented here):
//   modAmt   offset each pixel's lookup by last frame's colour (crawl, melt)
//   modRot   rotate the lookup by an amount set by colour (brightness-dependent swirl)
//   modScale zoom the lookup by brightness (fractal blooms)
//   modHue   push the lookup along colour-channel differences (colour edges flow like liquid)
//   colorama hue-rotate the feedback every frame (compounding rainbow trails)
//   posterize quantise the feedback (contour bands)
//   diffMix  |new - feedback| instead of new + feedback (recursive inversions)
//
//   fscene: feedback buffer (each chapter decides how much of last frame it keeps)
//   fpost:  composite + grade

#include <metal_stdlib>
using namespace metal;

struct U {
    float time, dt, resX, resY;
    float bass, mid, high, level;
    float beat, sinceBeat, flash, hue;
    float fade, mirror, present, mix;
    float tension, release, calm, width;
    float panB, panM, panH, minor;
    float melt, keyConf, pad0, pad1;
};

struct SceneP {
    float id, orient, texA, texB;
    float texMix, plateA, plateB, plateMix;
    float travel, speed, jewels, hueOff;
    float zoom, decay, fbRot, turb;
    float rise, curl, keep, gain;
    float segments, rot, progress, cool;
    float ca, bloomK, pad0, pad1;
    float modAmt, modRot, modScale, modHue;
    float colorama, posterize, diffMix, postAmt;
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

static inline float2 rot2(float2 v, float a) {
    float c = cos(a), s = sin(a);
    return float2(c * v.x - s * v.y, s * v.x + c * v.y);
}

static inline float luma(float3 c) { return dot(c, float3(0.3, 0.59, 0.11)); }

// Band i as heard on one side of the screen (lr: -1 left ... 1 right). A centred sound reads the same on both
// sides, so mono input looks exactly as before.
// A hard-panned sound dims on the far side and stands out a little on its own side.
static inline float sideAmt(float v, float pan, float lr) { return v * clamp(1.0 + 1.3 * pan * lr, 0.0, 1.3); }
static inline float specSide(constant float *spec, int i, float lr) { return sideAmt(spec[i], spec[64 + i], lr); }

static inline float3 rgb2hsv(float3 c) {
    float4 K = float4(0.0, -1.0 / 3.0, 2.0 / 3.0, -1.0);
    float4 p = c.g < c.b ? float4(c.bg, K.wz) : float4(c.gb, K.xy);
    float4 q = c.r < p.x ? float4(p.xyw, c.r) : float4(c.r, p.yzx);
    float d = q.x - min(q.w, q.y);
    return float3(abs(q.z + (q.w - q.y) / (6.0 * d + 1e-10)), d / (q.x + 1e-10), q.x);
}

static inline float3 hsv2rgb(float3 c) {
    float3 p = abs(fract(c.xxx + float3(1.0, 2.0 / 3.0, 1.0 / 3.0)) * 6.0 - 3.0);
    return c.z * mix(float3(1.0), saturate(p - 1.0), c.y);
}

static inline float2 screenP(float2 uv, constant U &u) {
    return float2((uv.x - 0.5) * (u.resX / u.resY), 0.5 - uv.y);   // y up, height = 1
}

// Deep, saturated cosine palette for the 2001 chapters.
static inline float3 sgPal(float t) {
    float3 c = 0.5 + 0.5 * cos(6.2831853 * (t + float3(0.0, 0.33, 0.67)));
    return c * c * 1.3;
}

// ================================================================ 0: Smoke & Mirrors (the original)

static inline float3 accentColor(float hue) {
    return mix(kHot, kAmber, 0.5 + 0.5 * sin(hue * 6.2831853));
}

static inline float3 specColor(float x, float hue) {
    float3 c = mix(kCherry, accentColor(hue), smoothstep(0.15, 0.6, x));
    return mix(c, kSilver, smoothstep(0.65, 1.0, x));
}

struct Kal { float2 kp; float fi; float ka; float seg; };

static inline Kal kaleido(float2 p, float segments, float rot) {
    Kal k;
    float N = max(segments, 2.0);
    k.seg = 2.0 * M_PI_F / N;
    float a = atan2(p.y, p.x) + rot;
    float ka = a - k.seg * floor(a / k.seg);
    k.ka = abs(ka - 0.5 * k.seg);
    k.kp = length(p) * float2(cos(k.ka), sin(k.ka));
    k.fi = k.ka / (0.5 * k.seg);
    return k;
}

static inline float breathe(constant U &u) { return 0.004 * sin(u.time * 1.3); }
static inline float ringR0(constant U &u) { return 0.15 + 0.035 * u.bass + 0.04 * u.beat + breathe(u); }

static float3 smokeEmission(float2 p, constant U &u, constant SceneP &s, constant float *spec) {
    float r = length(p);
    float t = u.time;
    Kal k = kaleido(p, s.segments, s.rot);
    float N = max(s.segments, 2.0);
    float NB = floor(clamp(100.0 / N, 6.0, 16.0));
    float bi = min(floor(k.fi * NB), NB - 1.0);
    float bf = fract(k.fi * NB);
    float si = (bi + 0.5) / NB * 63.0;
    int i0 = int(si);
    float lr = clamp(p.x * 4.0, -1.0, 1.0);
    float sv = mix(specSide(spec, i0, lr), specSide(spec, min(i0 + 1, 63), lr), si - float(i0));
    float R0 = ringR0(u);
    float L = 0.012 + 0.36 * sv * (0.6 + 0.4 * u.level);
    float barMask = smoothstep(0.08, 0.22, bf) * smoothstep(0.92, 0.78, bf);
    float radial = smoothstep(R0, R0 + 0.01, r) * (1.0 - smoothstep(R0 + L - 0.006, R0 + L + 0.006, r));
    float along = saturate((r - R0) / max(L, 1e-3));
    float3 rayCol = specColor(k.fi, u.hue);
    float3 emiss = rayCol * barMask * radial * mix(1.0, 0.3, along) * (0.35 + 0.7 * sv);
    emiss += rayCol * barMask * exp(-abs(r - (R0 + L)) * 260.0) * 1.2 * sv;
    float2 g = k.kp * 26.0;
    float2 gf = fract(g) - 0.5;
    float h = hash21(floor(g) + 11.0);
    float tw = fract(h * 13.7 + t * (0.4 + h));
    float spk = step(0.9, h) * exp(-dot(gf, gf) * 40.0) * pow(sin(tw * M_PI_F), 12.0);
    emiss += kSilver * spk * (0.05 + 1.4 * sideAmt(u.high, u.panH, lr)) * smoothstep(R0 + 0.02, R0 + 0.2, r);
    return emiss;
}

static float3 smokeComposite(float2 p, float3 trailsAndBloom, constant U &u, constant SceneP &s) {
    float r = length(p);
    float t = u.time;
    float hiSide = sideAmt(u.high, u.panH, clamp(p.x * 3.0, -1.0, 1.0));   // hats panned right silver the right
    Kal k = kaleido(p, s.segments, s.rot);
    float3 accent = accentColor(u.hue);
    float2 sp = k.kp * 2.2;
    float tt = t * 0.06;
    float2 w1 = float2(fbm(sp + float2(0.0, tt * 2.0), 4),
                       fbm(sp + float2(5.2, 1.3) - tt * 1.5, 4));
    float f = fbm(sp + 2.2 * w1 + float2(tt, -tt) + u.bass * 0.3, 5);
    float body = smoothstep(0.48, 0.85, f);
    float tendril = pow(saturate(1.0 - abs(f * 2.0 - 1.0) * 1.6), 6.0);
    float light = exp(-r * 2.4) * (0.6 + 1.4 * u.bass + 1.0 * u.beat);
    float3 smokeTint = mix(kSmoke, kCherry * 1.4, saturate(light * 0.9));
    smokeTint = mix(smokeTint, kSilver, smoothstep(0.7, 0.95, f) * hiSide);
    float3 smoke = smokeTint * (0.18 * body + 0.55 * tendril) * (0.22 + 0.9 * light + 0.35 * u.level);
    smoke *= smoothstep(1.4, 0.12, r);
    float R0 = ringR0(u);
    float3 col = kBlack + kWine * 0.10 * smoothstep(1.0, 0.0, r);
    col += smoke;
    col += trailsAndBloom;
    float rw = R0 + u.sinceBeat * 0.9;
    float sd = abs(k.kp.x - rw);
    float sw = (exp(-sd * 180.0) + 0.25 * exp(-sd * 25.0)) * exp(-u.sinceBeat * 3.2);
    col += mix(accent, kSilver, 0.35) * sw * 0.9;
    float seamD = r * (0.5 * k.seg - k.ka);
    col += kSilver * exp(-seamD * 700.0) * (0.02 + 0.10 * hiSide) * smoothstep(R0, R0 + 0.2, r);
    col += accent * u.flash * 0.18 * smoothstep(1.1, 0.0, r);
    return col;
}

// ================================================================ colour plates (optical-printer filters)

static float3 plateOne(float3 c, int id, float hue) {
    float l = luma(c);
    switch (id % 5) {
        case 1: return c.brg;                                                              // channel swap
        case 2: { float3 q = floor(pow(saturate(c), float3(0.6)) * 5.0) / 5.0;                          // posterised
                  return pow(q, float3(1.0 / 0.6)) * 1.2; }
        case 3: { float3 h = rgb2hsv(max(c, 0.0));                                       // inverted hues, extra saturation
                  return hsv2rgb(float3(fract(h.x + 0.5), min(1.0, h.y * 1.4), h.z)); }
        case 4: return abs(sin(c * 3.14159 * 1.25)) * (0.4 + 0.6 * smoothstep(0.0, 0.3, l)); // solarised
        default: return c;
    }
}

static float3 applyPlate(float3 c, constant SceneP &s, float hue) {
    float3 a = plateOne(c, int(s.plateA + 0.5), hue);
    if (s.plateMix < 0.001) return a;
    return mix(a, plateOne(c, int(s.plateB + 0.5), hue), s.plateMix);
}

// ================================================================ 1: Star Gate (slit-scan corridor)

static inline float2 slitSpace(float2 p, float orient) { return orient > 0.5 ? float2(p.y, p.x) : p; }

// The artwork pulled past the slit. Types follow the film's sources:
// 0 light lanes, 1 op art, 2 printed circuits, 3 moire, 4 architecture, 5 landscape walls.
static float3 corridorArt(int type, float x, float zz, float side, float lr, constant U &u, constant SceneP &s,
                          constant float *spec) {
    float hue = u.hue + s.hueOff;
    float sv = specSide(spec, int(min(abs(x) / 4.5, 1.0) * 63.0), lr);
    switch (type % 6) {
    case 0: {
        float lx = x * 9.0;
        float li = floor(lx), lf = lx - li;
        float svl = specSide(spec, int(min(abs(li + 0.5) / 40.0, 1.0) * 63.0), lr);
        float streak = smoothstep(0.45, 0.95, vnoise(float2(li * 3.7 + side * 9.1, zz * 0.5)));
        float core = exp(-abs(lf - 0.5) * 9.0);
        float fil = pow(vnoise(float2(x * 40.0, zz * 0.15)), 6.0);
        float3 tint = sgPal(li * 0.031 + zz * 0.01 + hue + side * 0.3);
        return tint * (core * streak * (0.2 + 1.8 * svl) + fil * (0.3 + 1.5 * sideAmt(u.high, u.panH, lr)))
             + sgPal(hue + side * 0.3 + 0.5) * 0.025;
    }
    case 1: {
        float w = sin(x * 5.0 + 2.2 * sin(zz * 0.22 + x * 0.35) + side);
        float band = smoothstep(0.55, 0.9, abs(w));
        float3 tint = sgPal(floor(x * 5.0 / 3.14159) * 0.11 + hue + zz * 0.008);
        return tint * band * (0.12 + 1.3 * sv);
    }
    case 2: {
        float2 g = float2(x * 3.0, zz * 0.9);
        float2 id = floor(g), f = fract(g);
        float h = hash21(id + float2(side * 17.0, 0.0));
        float along = smoothstep(0.07, 0.0, abs(f.x - 0.5)) * step(h, 0.65);
        float across = smoothstep(0.07, 0.0, abs(f.y - 0.5)) * step(0.45, h);
        float pad = smoothstep(0.2, 0.12, length(f - 0.5)) * step(0.8, h);
        float pulse = 0.5 + 0.5 * sin(zz * 2.0 - u.time * 6.0 + h * 20.0);
        float3 tint = sgPal(h * 0.4 + hue + side * 0.25);
        return tint * (max(along, across) * (0.3 + 0.7 * pulse) + pad * 1.6) * (0.2 + 1.4 * sv);
    }
    case 3: {
        float g1 = sin(x * 16.0 + zz * 0.3);
        float g2 = sin(x * 16.8 - zz * 0.25 + 0.4 * sin(zz * 0.05));
        float m = pow(0.5 + 0.5 * g1 * g2, 4.0);
        return sgPal(x * 0.05 + zz * 0.006 + hue) * m * (0.2 + 1.3 * sv);
    }
    case 4: {
        float2 g = float2(x * 1.6, zz * 0.55);
        float2 id = floor(g), f = fract(g);
        float h = hash21(id + float2(0.0, side * 5.0));
        float frame = max(smoothstep(0.04, 0.0, min(f.x, 1.0 - f.x)), smoothstep(0.04, 0.0, min(f.y, 1.0 - f.y)));
        float win = step(0.2, f.x) * step(f.x, 0.8) * step(0.25, f.y) * step(f.y, 0.75) * step(0.45, h);
        return sgPal(h * 0.3 + hue + 0.1) * (frame * 0.4 + win * (0.25 + 1.5 * sv));
    }
    default: {
        float hgt = fbm(float2(x * 1.1, zz * 0.9) + float2(0.0, side * 7.3), 5);
        float k = 6.0 + 4.0 * u.bass;
        float poster = floor(hgt * k) / k;
        float contour = smoothstep(0.44, 0.5, abs(fract(hgt * k) - 0.5));
        float land = smoothstep(0.32, 0.55, hgt);
        return sgPal(poster * 1.5 + hue + side * 0.2) * land * (0.12 + 0.3 * u.level)
             + sgPal(hue + poster + 0.5) * contour * land * (0.25 + 1.2 * u.high + 0.5 * u.bass);
    }
    }
}

static float3 corridor(float2 p, constant U &u, constant SceneP &s, constant float *spec) {
    float2 q = slitSpace(p, s.orient);
    float a = abs(q.y);
    float side = q.y >= 0.0 ? 1.0 : -1.0;
    float z = 0.5 / max(a, 0.002);
    float x = q.x * z;
    float zz = z + s.travel;
    float lr = clamp(p.x * 6.0, -1.0, 1.0);                     // each wall hears its own side
    float3 c = corridorArt(int(s.texA + 0.5), x, zz, side, lr, u, s, spec);
    if (s.texMix > 0.001) c = mix(c, corridorArt(int(s.texB + 0.5), x, zz, side, lr, u, s, spec), s.texMix);
    float3 avg = sgPal(u.hue + s.hueOff + side * 0.3) * 0.06;
    c = mix(avg, c, smoothstep(45.0, 10.0, z));                 // melt far detail instead of aliasing
    float zr = 1.0 + 40.0 * exp(-u.sinceBeat * 2.2);            // each kick: a gate of light rushes past
    c += float3(1.0, 0.93, 0.85) * exp(-abs(z - zr) / zr * 18.0) * exp(-u.sinceBeat * 1.2) * 0.8;
    c *= smoothstep(0.0, 0.012, a);
    return c;
}

static float3 slitGlow(float2 p, constant U &u, constant SceneP &s) {
    float d = abs(slitSpace(p, s.orient).y);
    float3 slitCol = sgPal(u.hue + s.hueOff + 0.15) + 0.25;
    return slitCol * exp(-d * 260.0) * (0.25 + 0.9 * u.level + 0.8 * u.beat)
         + float3(1.0) * exp(-d * 1400.0) * (0.5 + 0.5 * u.level);
}

// ================================================================ 2: Cloud Tank (+ Jewels)

static float2 curlField(float2 p, float t) {
    const float e = 0.01;
    float2 pp = p * 2.2 + float2(t * 0.03, -t * 0.02);
    float n1 = fbm(pp + float2(0.0, e), 2), n2 = fbm(pp - float2(0.0, e), 2);
    float n3 = fbm(pp + float2(e, 0.0), 2), n4 = fbm(pp - float2(e, 0.0), 2);
    return float2(n1 - n2, -(n3 - n4)) / (2.0 * e);
}

// Ink fed into the tank: three slowly orbiting nozzles (bass / mids / highs) and a fresh bloom on each kick.
static float3 inkEmission(float2 p, constant U &u, constant SceneP &s, constant float4 *bursts) {
    float3 e = float3(0.0);
    float hue = u.hue + s.hueOff;
    for (int i = 0; i < 3; i++) {
        float fi = float(i);
        float a = u.time * (0.05 + 0.02 * fi) + fi * 2.094 + s.hueOff * 6.28;
        float2 c = float2(cos(a), sin(a * 1.3)) * float2(0.5, 0.3);
        float band = i == 0 ? u.bass : (i == 1 ? u.mid : u.high);
        float d2 = dot(p - c, p - c);
        e += sgPal(hue + fi * 0.3) * exp(-d2 / (0.0006 + 0.003 * band)) * (0.15 + 2.0 * band);
    }
    for (int i = 0; i < 4; i++) {
        float4 b = bursts[i];                                    // x, y, age, hue
        if (b.z < 1.5) {
            float r = 0.03 + b.z * 0.12;
            float d2 = dot(p - b.xy, p - b.xy);
            e += sgPal(b.w) * exp(-d2 / (r * r)) * exp(-b.z * 3.0) * 2.0;
        }
    }
    return e;
}

static float3 stars(float2 p, float t, float high) {
    float3 c = float3(0.0);
    for (int l = 0; l < 2; l++) {
        float sc = l == 0 ? 45.0 : 95.0;
        float2 g = p * sc + float2(t * 0.25 * float(l + 1), 0.0);
        float2 id = floor(g), f = fract(g) - 0.5;
        float h = hash21(id + float(l) * 31.0);
        float2 off = float2(hash21(id + 7.0), hash21(id + 13.0)) - 0.5;
        float d = length(f - off * 0.7);
        float b = step(0.93, h) * (h - 0.93) * 14.0 * (0.6 + 0.4 * sin(t * 3.0 + h * 50.0)) * (1.0 + 1.5 * high);
        c += float3(0.8, 0.85, 1.0) * b * smoothstep(0.09, 0.0, d) * (l == 0 ? 1.2 : 0.6);
    }
    return c;
}

// Kick flares: a star igniting at each burst, with diffraction spikes.
static float3 flares(float2 p, constant U &u, constant float4 *bursts) {
    float3 c = float3(0.0);
    for (int i = 0; i < 4; i++) {
        float4 b = bursts[i];
        if (b.z < 2.0) {
            float2 d = p - b.xy;
            float fade = exp(-b.z * 2.5);
            float core = 0.004 / (dot(d, d) + 0.0004);
            float spikes = exp(-abs(d.x) * 300.0) * exp(-abs(d.y) * 9.0) + exp(-abs(d.y) * 300.0) * exp(-abs(d.x) * 9.0);
            c += (sgPal(b.w) + 0.4) * (core * 0.08 + spikes * 0.6) * fade;
        }
    }
    return c;
}

// Faceted octahedra descending through the tank, intersected analytically (8 planes each).
static float3 jewels(float2 p, constant U &u, float amt, float hue) {
    float3 rd = normalize(float3(p, 1.6));
    float3 col = float3(0.0);
    for (int i = 0; i < 6; i++) {
        float fi = float(i);
        float h1 = hash21(float2(fi, 3.0)), h2 = hash21(float2(fi, 9.0));
        float3 c = float3((h1 - 0.5) * 3.2, 1.7 - fract(h2 + u.time * (0.010 + 0.008 * h1)) * 3.4, 4.0 + h2 * 3.0);
        float ang = u.time * (0.15 + 0.25 * h2) + fi;
        float size = 0.26 + 0.1 * h1;
        float2 sc = c.xy * 1.6 / c.z;                          // projected centre and radius
        float sr = size * 1.6 / c.z;
        float dc = length(p - sc);
        col += sgPal(hue + fi * 0.17 + 0.2) * exp(-max(dc - sr * 0.6, 0.0) / (sr * 0.5)) * 0.12 * (0.6 + u.high + u.beat);
        if (dc > sr * 1.15) continue;                          // cheap reject: only nearby pixels do the facet test
        float3 o = -c, d = rd;
        float3 L = normalize(float3(0.3, 0.8, -0.5));
        o.xz = rot2(o.xz, ang); d.xz = rot2(d.xz, ang); L.xz = rot2(L.xz, ang);
        o.yz = rot2(o.yz, 0.6); d.yz = rot2(d.yz, 0.6); L.yz = rot2(L.yz, 0.6);
        float tE = -1e9, tE2 = -1e9, tX = 1e9;
        float3 nE = float3(0.0);
        bool miss = false;
        for (int k = 0; k < 8; k++) {
            float3 n = float3((k & 1) ? 1.0 : -1.0, (k & 2) ? 1.0 : -1.0, (k & 4) ? 1.0 : -1.0);
            float dn = dot(n, d), on = size - dot(n, o);
            if (abs(dn) < 1e-5) { if (on < 0.0) miss = true; continue; }
            float tt = on / dn;
            if (dn < 0.0) {
                if (tt > tE) { tE2 = tE; tE = tt; nE = n; } else if (tt > tE2) { tE2 = tt; }
            } else {
                tX = min(tX, tt);
            }
        }
        if (!miss && tE < tX && tE > 0.0) {
            float3 n = normalize(nE);
            float facet = dot(n, L);
            float edge = exp(-(tE - tE2) * 60.0);
            float3 base = sgPal(hue + fi * 0.17 + facet * 0.35);
            float inner = 0.6 + 0.4 * sin(u.time * 2.0 + fi * 1.7 + facet * 6.0);   // light moving inside
            col += base * (0.45 + 0.9 * max(facet, 0.0)) * (0.7 + 1.2 * u.high + 0.9 * u.beat) * inner
                 + float3(1.0) * pow(max(facet, 0.0), 24.0) * 1.5
                 + (sgPal(hue + 0.5) + 0.5) * edge * 1.4;
        }
    }
    return col * amt;
}

// ================================================================ 3: Landscapes (false-colour flyover)

static float terrainH(float2 w, int type) {
    switch (type % 3) {
        case 1: { float h = fbm(w * 0.8, 4); return mix(floor(h * 6.0) / 6.0, h, 0.15); }  // mesas
        case 2: { float h = fbm(w, 4); return (1.0 - abs(2.0 * h - 1.0)) * 0.85; }         // ridges
        default: return fbm(w, 5);                                                          // highlands
    }
}

static float terrainBlend(float2 w, constant SceneP &s) {
    float h = terrainH(w, int(s.texA + 0.5));
    if (s.texMix > 0.001) h = mix(h, terrainH(w, int(s.texB + 0.5)), s.texMix);
    return h;
}

static float3 landscape(float2 p, constant U &u, constant SceneP &s) {
    float hue = u.hue + s.hueOff;
    const float horizon = 0.12;
    float alt = 0.32 + 0.04 * sin(u.time * 0.17) - 0.05 * u.bass;
    float3 skyLow = sgPal(hue + 0.55) * 0.32, skyHigh = sgPal(hue + 0.75) * 0.03;
    if (p.y >= horizon) {
        float y = p.y - horizon;
        float3 sky = mix(skyLow, skyHigh, smoothstep(0.0, 0.35, y));
        float sunX = 0.35 * sin(u.time * 0.013 + s.hueOff * 6.0);
        float sun = exp(-length(float2(p.x - sunX, y - 0.06)) * 14.0) * (0.4 + 0.8 * u.bass);
        float bands = fbm(float2(p.x * 2.0 + s.travel * 0.02, y * 9.0), 3);
        sky += sgPal(hue + 0.3) * smoothstep(0.55, 0.8, bands) * 0.15 * smoothstep(0.0, 0.05, y);
        return sky + sgPal(hue + 0.1) * sun * 0.6 + sgPal(hue + 0.5) * exp(-y * 40.0) * 0.2;
    }
    float z = alt / (horizon - p.y);
    float x = p.x * z;
    float zz = z + s.travel;
    float2 w = float2(x, zz) * 0.42;
    float h = terrainBlend(w, s);
    const float e = 0.02;
    float hx = terrainBlend(w + float2(e, 0.0), s) - h;
    float hz = terrainBlend(w + float2(0.0, e), s) - h;
    float3 n = normalize(float3(-hx, e * 0.6, -hz));
    float diff = saturate(dot(n, normalize(float3(-0.5, 0.6, 0.6))));
    float water = smoothstep(0.405, 0.395, h);
    float3 land = sgPal(h * 2.2 + hue) * (0.06 + 0.9 * diff * diff);
    land += sgPal(hue + 0.5) * smoothstep(0.45, 0.5, abs(fract(h * 22.0) - 0.5)) * (0.12 + 0.8 * u.high);
    float glint = pow(saturate(vnoise(float2(x * 3.0, zz * 0.6))), 8.0);
    float3 wat = mix(skyLow, sgPal(hue + 0.6) * 0.2, 0.5) * (0.4 + 0.5 * u.level) + glint * (0.2 + 1.0 * u.high);
    float3 col = mix(land, wat, water);
    return mix(col, skyLow, 1.0 - exp(-z * 0.03));             // distance haze
}

// ================================================================ 4: Alignment (prelude)

static float3 alignmentPost(float2 p, float3 trails, constant U &u, constant SceneP &s) {
    float hue = u.hue + s.hueOff;
    float3 c = trails * 0.5 + stars(p, u.time * 0.3, u.high) * 0.9;
    float2 pc = float2(0.0, -1.62 + 0.1 * s.progress);
    float R = 1.3;
    float r = length(p - pc);
    if (r < R) {
        float2 lp = (p - pc) / R;
        float zs = sqrt(max(1.0 - dot(lp, lp), 0.0));
        float bands = sin(lp.y * 38.0 + fbm(float2(lp.x * 3.0 + u.time * 0.01, lp.y * 12.0), 4) * 4.0);
        float3 base = mix(float3(0.45, 0.26, 0.14), float3(0.92, 0.82, 0.66), smoothstep(-0.6, 0.6, bands));
        float lit = saturate(dot(normalize(float3(lp, zs)), normalize(float3(0.5, 0.6, 0.4))));
        c = base * (0.05 + 0.6 * lit) * (0.9 + 0.3 * u.bass);
    }
    c += float3(0.6, 0.7, 1.0) * exp(-abs(r - R) * 60.0) * (0.25 + 0.6 * u.bass);
    for (int i = 0; i < 4; i++) {
        float fi = float(i);
        float sx = (hash21(float2(fi, 2.0)) - 0.5) * 1.2;
        float2 mc = float2(mix(sx, 0.0, smoothstep(0.0, 0.85, s.progress)), -0.18 + fi * 0.17);
        float mr = 0.012 + 0.008 * hash21(float2(fi, 5.0));
        float disc = smoothstep(mr, mr * 0.8, length(p - mc));
        float lit = saturate(0.5 + (p.x - mc.x) / mr * 0.6);
        c = mix(c, float3(0.85, 0.82, 0.78) * lit, disc);
    }
    float open = smoothstep(0.8, 1.0, s.progress);              // as they align, a line of light opens
    c += (sgPal(hue + 0.15) + 0.3) * exp(-abs(p.x) * 300.0) * open * (0.6 + u.level);
    return c;
}

// ================================================================ 5: Feedback (Hydra-inspired patches)

// Cellular (Voronoi) distance: x = nearest, y = second nearest, z = id of the nearest cell.
static float3 voronoi(float2 p, float t) {
    float2 i = floor(p), f = fract(p);
    float d1 = 8.0, d2 = 8.0, id = 0.0;
    for (int y = -1; y <= 1; y++) {
        for (int x = -1; x <= 1; x++) {
            float2 g = float2(float(x), float(y));
            float h = hash21(i + g), h2 = hash21(i + g + 17.0);
            float2 o = 0.5 + 0.4 * sin(t * 0.5 + 6.2831 * float2(h, h2));
            float d = length(g + o - f);
            if (d < d1) { d2 = d1; d1 = d; id = h; } else if (d < d2) { d2 = d; }
        }
    }
    return float3(d1, d2, id);
}

// The fresh image fed into the loop each frame; the loop itself does most of the work.
static float3 feedbackSource(int patch, float2 p, constant U &u, constant SceneP &s) {
    float hue = u.hue + s.hueOff;
    switch (patch % 4) {
    case 0: {   // Melt: oscillator stripes folded into a kaleidoscope
        Kal k = kaleido(p, s.segments, s.rot);
        float f = 16.0 + 26.0 * u.mid;
        float ph = u.time * 0.7;
        float3 o = 0.5 + 0.5 * sin(float3(k.kp.x * f + ph, k.kp.x * f + ph + 2.0 + 3.0 * u.bass, k.kp.x * f + ph + 4.0));
        return o * smoothstep(0.9, 0.15, length(p)) * (0.35 + 1.2 * u.level);
    }
    case 1: {   // Tunnel: a polygon outline that breathes with the bass
        float N = max(s.segments, 3.0);
        float a = atan2(p.x, p.y) + s.rot;
        float r = 6.2831853 / N;
        float dd = cos(floor(0.5 + a / r) * r - a) * length(p);
        float R = 0.1 + 0.08 * u.bass + 0.05 * u.beat;
        return sgPal(hue + u.time * 0.05) * exp(-abs(dd - R) * 110.0) * (0.6 + 1.5 * u.level);
    }
    case 2: {   // Chroma Flow: slow noise bands
        float n = fbm(p * 2.5 + float2(u.time * 0.07, -u.time * 0.05), 4);
        return sgPal(n * 2.0 + hue) * smoothstep(0.45, 0.7, n) * (0.25 + 1.0 * u.bass);
    }
    default: {  // Bloom: Voronoi cell walls
        float3 v = voronoi(p * (4.0 + 2.0 * u.mid) + float2(0.0, u.time * 0.05), u.time);
        float wall = smoothstep(0.07, 0.0, v.y - v.x);
        return sgPal(hue + v.z * 0.4) * (wall * (0.4 + 1.6 * u.high) + exp(-v.x * 6.0) * 0.15 * (0.3 + u.bass));
    }
    }
}

// ================================================================ 6: Trinity (after Twin Peaks: The Return, Part 8)

// Log-polar coordinates: as `travel` grows the cloud streams out of the centre, an endless push-in.
static float3 trinity(float2 p, constant U &u, constant SceneP &s) {
    float r = length(p) + 1e-4;
    float2 d = p / r;
    float z = log(r) * 1.6 + s.travel;
    float stage = s.progress;
    float swirl = smoothstep(0.35, 0.7, stage) * 1.8;                 // inside the cloud: a vortex
    float2 dd = rot2(d, swirl * z * 0.35 + u.time * 0.05 * swirl);
    float2 w = float2(fbm(dd * 1.7 + float2(z * 0.8, -z * 0.3), 4), fbm(dd * 1.9 + float2(-z * 0.5, z * 0.9) + 4.7, 4));
    float cloud = fbm(dd * 2.2 + 1.8 * w + float2(z * 1.1, z * 0.4), 4);
    float billow = pow(smoothstep(0.45, 0.85, cloud), 1.5) * (0.25 + 0.6 * u.level + 0.4 * u.bass);
    float core = exp(-r * (7.0 - 3.0 * u.bass)) * (0.6 + 1.2 * u.beat) * (1.0 - smoothstep(0.55, 0.8, stage));
    float2 ec = float2(z * 7.0, atan2(p.y, p.x) * 18.0 / 3.14159);     // embers streaming outward
    float2 ef = fract(ec);
    float h = hash21(floor(ec));
    float spark = step(0.94 - 0.05 * u.high, h) * exp(-abs(ef.y - 0.5) * 9.0)
                * smoothstep(0.0, 0.4, ef.x) * smoothstep(1.0, 0.6, ef.x);
    float v = billow * (0.5 + 0.8 * cloud) + core + spark * (0.8 + 1.6 * u.high) * smoothstep(0.03, 0.15, r);
    v *= 1.0 - 0.75 * smoothstep(0.78, 0.95, stage);                  // the dark before the orb
    return float3(v);
}

static float3 trinityPost(float2 p, float3 trails, float3 bloom, constant U &u, constant SceneP &s) {
    float3 c = trails + bloom * s.bloomK;
    float l = luma(c);
    c = float3(l) * float3(1.0, 0.96, 0.9);                            // black and white, faintly warm
    float g = hash21(p * u.resY + float2(floor(u.time * 24.0) * 17.0, 3.0)) - 0.5;
    c += g * (0.05 + 0.04 * u.high) * (0.25 + l);                      // heavy film grain
    float orb = smoothstep(0.75, 0.9, s.progress);
    if (orb > 0.0) {
        float r = length(p - float2(0.0, 0.02 * sin(u.time * 0.4)));
        float3 gold = float3(1.0, 0.72, 0.28);
        c += gold * orb * (exp(-r * 16.0) * (1.2 + 0.8 * u.bass) + exp(-r * 4.0) * 0.25 + smoothstep(0.045, 0.04, r) * 0.8);
    }
    return c;
}

// ================================================================ 7: The Void (after Enter the Void)

static inline float3 neon(float t) {                                   // red neon, violet and cyan accents
    float x = fract(t);
    float3 a = float3(1.0, 0.06, 0.16), b = float3(0.75, 0.1, 1.0), c = float3(0.1, 0.75, 1.0);
    return x < 0.6 ? mix(a, b, x / 0.6) : mix(b, c, (x - 0.6) / 0.4);
}

// Fractal neon organisms: iterate z -> |z| / |z|^2 + c and light the filaments where successive radii agree.
static float3 voidFern(float2 p, constant U &u, constant SceneP &s) {
    float2 z = rot2(p, s.rot) * (1.5 - 0.3 * u.bass);
    if (s.segments > 2.5) z = kaleido(z, s.segments, 0.0).kp;
    float2 c = float2(-0.66, -0.55) + 0.1 * float2(sin(u.time * 0.07 + s.hueOff * 6.0), cos(u.time * 0.051))
             + float2(0.05, -0.04) * u.mid;
    float prev = 0.0;
    float3 col = float3(0.0);
    for (int i = 0; i < 11; i++) {
        z = abs(z) / max(dot(z, z), 1e-4) + c;
        float l = length(z);
        col += neon(float(i) * 0.02 + u.hue * 0.1 + s.hueOff * 0.2) * exp(-abs(l - prev) * 12.0);
        prev = l;
    }
    col = max(col * 0.11 - 0.04, 0.0);                                  // crush the haze: neon on black
    return col * (0.5 + 0.9 * u.bass + 0.7 * u.beat) * (1.0 - 0.7 * smoothstep(0.55, 0.8, s.progress));
}

static float3 voidPost(float2 p, float3 trails, float3 bloom, constant U &u, constant SceneP &s) {
    float3 c = trails + bloom * s.bloomK;
    float amt = smoothstep(0.45, 0.7, s.progress);                     // bokeh: drifting over a neon city
    if (amt > 0.0) {
        for (int l = 0; l < 2; l++) {
            float sc = l == 0 ? 6.0 : 11.0;
            float2 g = p * sc + float2(u.time * 0.15 * float(l + 1), s.travel * 0.3);
            float2 id = floor(g), f = fract(g) - 0.5;
            float h = hash21(id + float(l) * 7.0);
            float2 o = float2(hash21(id + 3.0), hash21(id + 9.0)) - 0.5;
            float rad = 0.18 + 0.15 * h;
            float disc = smoothstep(rad, rad * 0.85, length(f - o * 0.4)) * step(0.55, h);
            float tw = 0.6 + 0.4 * sin(u.time * (1.0 + 2.0 * h) + h * 30.0);
            c += neon(h * 0.8 + 0.1) * disc * tw * (0.25 + 0.6 * u.level) * (l == 0 ? 0.6 : 0.35) * amt;
        }
    }
    float birth = smoothstep(0.82, 1.0, s.progress);                   // a tunnel of warm light opens
    float r = length(p);
    c += float3(1.0, 0.75, 0.8) * birth * (exp(-r * 3.0) * 1.2 + exp(-abs(r - birth * 0.5) * 30.0) * 0.4);
    c = mix(c, max(float3(0.0), 1.1 - c) * 0.7, u.beat * 0.18 * smoothstep(0.3, 0.7, u.bass));  // mild kick inversion
    return c;
}

// ================================================================ 8: Phosphenes (form constants)

// A planform in cortical coordinates X = (log r, theta) (Bressloff & Cowan's retino-cortical map).
// Angular frequencies stay whole numbers so nothing seams at theta = pi.
static float planform(int type, float2 X, float n) {
    switch (type % 6) {
        case 0: return cos(X.x * 9.0);                                 // tunnel: rings
        case 1: return cos(X.y * n);                                    // funnel: rays
        case 2: return cos(X.x * 7.0 + X.y * floor(n * 0.5));           // spiral
        case 3: {                                                       // honeycomb lattice
            float m = floor(0.433 * n + 0.5);
            return (cos(X.x * 6.0) + cos(3.0 * X.x + m * X.y) + cos(-3.0 * X.x + m * X.y)) / 1.5 - 0.5;
        }
        case 4: return cos(X.x * 8.0) * cos(X.y * floor(n * 0.5));      // checkerboard
        default: {                                                      // cobweb: thin spokes and rings
            float spokes = 1.0 - smoothstep(0.0, 0.12, abs(sin(X.y * floor(n * 0.5))));
            float rings = 1.0 - smoothstep(0.0, 0.12, abs(sin(X.x * 5.0)));
            return max(spokes, rings) * 2.0 - 1.0;
        }
    }
}

static float3 phosphenes(float2 p, constant U &u, constant SceneP &s) {
    float r = length(p) + 1e-3;
    float th = atan2(p.y, p.x);
    float breathe = 0.05 * sin(u.time * 0.5) + 0.09 * u.bass;          // surfaces "breathe"
    float2 X = float2(log(r) * (1.0 + breathe) - s.travel, th + s.rot);
    float2 wp = float2(fbm(p * 2.0 + u.time * 0.05, 3), fbm(p * 2.0 + 7.0 - u.time * 0.04, 3)) - 0.5;
    X += wp * float2(0.5, 0.35);                                        // "drifting"
    float n = max(s.segments, 4.0);
    float v = planform(int(s.texA + 0.5), X, n);
    if (s.texMix > 0.001) v = mix(v, planform(int(s.texB + 0.5), X, n), s.texMix);
    float line = exp(-abs(v) * (6.0 + 6.0 * u.high));                  // bright fringes where the pattern crosses zero
    float band = smoothstep(0.3, 0.9, v);
    float3 tint = sgPal(X.x * 0.12 + u.hue + s.hueOff), tint2 = sgPal(X.x * 0.12 + u.hue + s.hueOff + 0.4);
    float fovea = smoothstep(0.02, 0.12, r);
    float3 c = (tint * line * (0.5 + 1.2 * u.level + 0.8 * u.beat) + tint2 * band * 0.25) * fovea;
    return c + float3(1.0, 0.95, 0.9) * exp(-r * 25.0) * 0.4 * (0.5 + u.bass);
}

static float3 phosphenePost(float2 p, float3 trails, float3 bloom, constant U &u, constant SceneP &s) {
    float3 c = trails + bloom * s.bloomK + float3(0.03, 0.03, 0.04);  // eigengrau: the dark is never black
    float sn = hash21(p * u.resY * 0.5 + float2(floor(u.time * 30.0) * 13.0, 1.0)) - 0.5;
    return c + sn * (0.03 + 0.08 * u.high);                             // visual snow
}

// ================================================================ 9: Rail (an original rhythm-runner)

static inline float trackX(float z) { return 1.8 * sin(z * 0.09) + 0.9 * sin(z * 0.041 + 1.3); }

static float3 rail(float2 p, constant U &u, constant SceneP &s, constant float *spec) {
    float hue = u.hue + s.hueOff;
    float T = s.travel;
    float2 shake = float2(hash21(float2(floor(u.time * 40.0), 1.0)), hash21(float2(floor(u.time * 40.0), 2.0))) - 0.5;
    float2 q = rot2(p + shake * 0.012 * u.beat, -(trackX(T + 6.0) - trackX(T)) * 0.12);   // bank into the curves
    const float horizon = 0.08, H = 0.22;
    float3 accent = sgPal(hue);
    float2 vp = q - float2(0.0, horizon);
    float vr = length(vp);
    float rings = exp(-abs(fract(log(vr + 1e-3) * 1.5 - T * 0.08) - 0.5) * 10.0);
    float3 col = kCherry * rings * 0.10 * smoothstep(0.02, 0.4, vr) + accent * exp(-vr * 9.0) * (0.35 + 0.8 * u.level);
    if (q.y < horizon - 0.001) {
        float z = H / (horizon - q.y);
        float zz = z + T;
        float x = q.x * z - (trackX(zz) - trackX(T));
        const float W = 0.55;
        float edge = abs(x) - W;
        float on = smoothstep(0.02, -0.02, edge);
        float fog = exp(-z * 0.035);
        float seam = smoothstep(0.44, 0.5, abs(fract(zz * 0.5) - 0.5));
        float lanes = smoothstep(0.035, 0.0, abs(abs(x) - W / 3.0)) + smoothstep(0.02, 0.0, abs(x));
        float sheen = pow(0.5 + 0.5 * sin(x * 2.0 + zz * 0.03), 6.0);
        float sv = specSide(spec, int(min(abs(x) / W, 1.0) * 40.0), clamp(x * 4.0, -1.0, 1.0));
        float3 surf = float3(0.02, 0.02, 0.03) + float3(0.5, 0.52, 0.6) * sheen * 0.12
                    + accent * seam * (0.15 + 0.8 * u.bass) + (sgPal(hue + 0.3) + 0.2) * lanes * (0.15 + 0.9 * sv);
        float rails = exp(-abs(edge) * 60.0 / (1.0 + z * 0.15)) * (0.8 + 1.2 * u.beat);
        float zr = 1.0 + 30.0 * exp(-u.sinceBeat * 2.6);               // each kick: a bar of light comes at you
        float bar = exp(-abs(z - zr) / zr * 20.0) * exp(-u.sinceBeat * 1.4) * on;
        col = mix(col, surf * fog, on) + ((accent + 0.3) * rails + float3(1.0, 0.9, 0.8) * bar * 1.4) * fog;
    }
    for (int i = 0; i < 6; i++) {                                       // hoops standing over the track
        float zg = (floor(T / 9.0) + float(i) + 1.0) * 9.0 - T;
        float X = trackX(T + zg) - trackX(T);
        float2 c = float2(X / zg, horizon + (0.55 - H) / zg);
        float d = abs(length(q - c) - 0.62 / zg);
        col += (sgPal(hue + float(i) * 0.12) + 0.2) * exp(-d * 260.0 * zg / (zg + 4.0)) * exp(-zg * 0.04) * (0.6 + 1.0 * u.beat);
    }
    return col;
}

// ================================================================ the desktop, melting

// The screen as it was when the show began: columns drip at their own pace (bright pixels faster), the
// whole sheet swirls, splits into colour fringes and dissolves in patches into the scene beneath.
static float3 meltDesktop(float2 uv, float3 scene, constant U &u, texture2d<float> desk, thread float &w) {
    constexpr sampler zs(address::clamp_to_zero, filter::linear);
    float m = u.melt;
    float e = m * m;
    float aspect = u.resX / u.resY;
    float colN = fbm(float2(uv.x * 9.0, 3.7), 3);
    float l0 = luma(desk.sample(zs, uv).rgb);
    float drip = e * (0.15 + 0.85 * colN) * (0.6 + 0.8 * l0) * 0.9;
    float2 c = (uv - 0.5) * float2(aspect, 1.0);
    c = rot2(c, e * (1.8 * (fbm(c * 2.0 + 5.0, 2) - 0.5) + 0.3 * u.bass));
    float2 suv = c / float2(aspect, 1.0) + 0.5;
    suv.y -= drip;
    suv += (float2(vnoise(uv * 24.0 + u.time * 0.7), vnoise(uv * 24.0 + 7.0 - u.time * 0.7)) - 0.5) * 0.03 * e;
    float split = 0.014 * e;
    float3 dk = float3(desk.sample(zs, suv + float2(split, 0.0)).r, desk.sample(zs, suv).g,
                       desk.sample(zs, suv - float2(split, 0.0)).b);
    dk = mix(dk, dk * (scene * 2.2 + 0.15), smoothstep(0.15, 0.75, m));      // pulled toward the scene's colours
    float n = fbm(uv * float2(5.0, 3.0) + 2.0, 3);
    w = smoothstep(m * 1.3 - 0.25, m * 1.3 - 0.05, n) * (1.0 - smoothstep(0.85, 1.0, m));
    return dk;
}

// ================================================================ dispatch

static float3 sceneFeed(constant SceneP &s, float3 fb, float2 p, constant U &u, constant float *spec,
                        constant float4 *bursts) {
    float3 e;
    switch (int(s.id + 0.5)) {
        case 0: e = smokeEmission(p, u, s, spec); break;
        case 1: e = corridor(p, u, s, spec); break;
        case 2: e = inkEmission(p, u, s, bursts); break;
        case 3: e = landscape(p, u, s); break;
        case 5: {
            e = feedbackSource(int(s.texA + 0.5), p, u, s);
            if (s.texMix > 0.001) e = mix(e, feedbackSource(int(s.texB + 0.5), p, u, s), s.texMix);
            break;
        }
        case 6: e = trinity(p, u, s); break;
        case 7: e = voidFern(p, u, s); break;
        case 8: e = phosphenes(p, u, s); break;
        case 9: e = rail(p, u, s, spec); break;
        default: e = float3(0.0); break;
    }
    float3 sum = fb * s.keep + e * s.gain;
    if (s.diffMix > 0.001) sum = mix(sum, abs(e * s.gain * 2.0 - fb * s.keep), s.diffMix);
    return sum;
}

static float3 scenePost(constant SceneP &s, float2 p, float3 trails, float3 bloom, constant U &u,
                        constant float4 *bursts) {
    float hue = u.hue + s.hueOff;
    switch (int(s.id + 0.5)) {
        case 0: return smokeComposite(p, trails + bloom * s.bloomK, u, s);
        case 1: return applyPlate(trails + bloom * s.bloomK + slitGlow(p, u, s), s, hue) + sgPal(hue + 0.5) * u.flash * 0.1;
        case 2: {
            float3 c = trails + bloom * s.bloomK;
            c += stars(p, u.time, u.high) * (1.0 - smoothstep(0.2, 1.0, luma(trails)));
            c += flares(p, u, bursts);
            if (s.jewels > 0.001) c += jewels(p, u, s.jewels, hue);
            return c;
        }
        case 3: return applyPlate(trails + bloom * s.bloomK, s, hue);
        case 5: return trails + bloom * s.bloomK;
        case 6: return trinityPost(p, trails, bloom, u, s);
        case 7: return voidPost(p, trails, bloom, u, s);
        case 8: return phosphenePost(p, trails, bloom, u, s);
        case 9: return trails + bloom * s.bloomK;
        default: return alignmentPost(p, trails, u, s);
    }
}

// ================================================================ pass 1: feedback buffer
fragment float4 fscene(VOut in [[stage_in]],
                       constant U &u [[buffer(0)]],
                       constant float *spec [[buffer(1)]],
                       constant SceneP &A [[buffer(2)]],
                       constant SceneP &B [[buffer(3)]],
                       constant float4 *bursts [[buffer(4)]],
                       texture2d<float> prev [[texture(0)]],
                       texture2d<float> desk [[texture(1)]]) {
    constexpr sampler ls(address::clamp_to_zero, filter::linear);
    float aspect = u.resX / u.resY;
    float2 p = screenP(in.uv, u);
    float t = u.time;
    float m = u.mix;

    // last frame, warped by a blend of both chapters' settings
    float zoom = mix(A.zoom, B.zoom, m), fbRot = mix(A.fbRot, B.fbRot, m), turbAmt = mix(A.turb, B.turb, m);
    float rise = mix(A.rise, B.rise, m), curl = mix(A.curl, B.curl, m), cool = mix(A.cool, B.cool, m);
    float decay = mix(A.decay, B.decay, m);
    float mAmt = mix(A.modAmt, B.modAmt, m), mRot = mix(A.modRot, B.modRot, m);
    float mScale = mix(A.modScale, B.modScale, m), mHue = mix(A.modHue, B.modHue, m);
    float rama = mix(A.colorama, B.colorama, m);
    float bins = max(A.posterize, B.posterize), postAmt = mix(A.postAmt, B.postAmt, m);   // fixed bins, fading strength
    float k60 = u.dt * 60.0;
    float2 q = rot2(p * zoom * (1.0 - 0.004 * u.tension * k60), fbRot);   // a build pulls everything inward
    q.x -= u.panM * 0.0012 * k60;                                          // trails drift toward the sound
    if (mAmt + abs(mRot) + mScale + mHue > 0.0) {
        float3 m0 = prev.sample(ls, in.uv).rgb;                  // last frame modulates its own lookup
        if (mScale > 0.0) q *= 1.0 / (1.0 + mScale * (luma(m0) - 0.3));
        if (mRot != 0.0) q = rot2(q, (m0.r - m0.b) * mRot);
        if (mAmt > 0.0) q += (m0.rg - 0.5) * mAmt;
        if (mHue > 0.0) q += float2(m0.g - m0.r, m0.b - m0.g) * mHue / u.resY;
    }
    if (turbAmt > 0.0) {
        float2 turb = float2(vnoise(p * 4.0 + float2(t * 0.3, 0.0)), vnoise(p * 4.0 + float2(7.3, -t * 0.3))) - 0.5;
        q += turb * turbAmt;
    }
    if (curl > 0.0) q -= curlField(p, t) * curl;                 // ink swirls along a curl-noise flow
    q.y -= rise;
    float3 fb = prev.sample(ls, float2(q.x / aspect + 0.5, 0.5 - q.y)).rgb;
    fb = mix(fb, luma(fb) * float3(0.75, 0.55, 0.70), cool);
    if (rama > 0.0) {                                            // compounding hue rotation
        float3 h = rgb2hsv(max(fb, 0.0));
        h.x = fract(h.x + rama);
        fb = hsv2rgb(h);
    }
    if (bins > 1.5 && postAmt > 0.001) {
        float3 pz = pow(floor(pow(saturate(fb), float3(0.6)) * bins + 0.5) / bins, float3(1.0 / 0.6));
        fb = mix(fb, pz, postAmt);
    }
    fb *= decay;

    float3 a = fb, b = fb;
    if (m < 0.999) a = sceneFeed(A, fb, p, u, spec, bursts);
    if (m > 0.001) b = sceneFeed(B, fb, p, u, spec, bursts);
    float3 col = mix(a, b, m);
    if (u.melt < 0.999) {                                        // the desktop's colours seed the trails
        float2 duv = float2(u.mirror > 0.5 ? 1.0 - in.uv.x : in.uv.x, in.uv.y);
        float3 dk = pow(desk.sample(ls, duv).rgb, float3(2.2));
        col += dk * 0.035 * (1.0 - u.melt) * (1.0 - u.melt) * k60;
    }
    return float4(min(col, float3(6.0)), 1.0);
}

// ================================================================ pass 2: composite + grade
fragment float4 fpost(VOut in [[stage_in]],
                      constant U &u [[buffer(0)]],
                      constant SceneP &A [[buffer(2)]],
                      constant SceneP &B [[buffer(3)]],
                      constant float4 *bursts [[buffer(4)]],
                      texture2d<float> src [[texture(0)]],
                      texture2d<float> desk [[texture(1)]]) {
    constexpr sampler ls(address::clamp_to_edge, filter::linear);
    float2 uv = in.uv;
    if (u.mirror > 0.5) uv.x = 1.0 - uv.x;
    float2 d = uv - 0.5;
    float2 p = screenP(uv, u);
    float m = u.mix;

    float ca = mix(A.ca, B.ca, m) + 0.004 * u.width;         // wide stereo spreads the fringes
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
    if (m < 0.999) a = scenePost(A, p, trails, bloom, u, bursts);
    if (m > 0.001) b = scenePost(B, p, trails, bloom, u, bursts);
    float3 col = mix(a, b, m);

    // song structure: a build drains the colour, the drop floods it back with a surge of bloom
    col += bloom * 0.1 * u.release;
    col = max(mix(float3(luma(col)), col, 1.0 - 0.45 * u.tension + 0.35 * u.release), 0.0);

    // grade: ACES-ish tonemap, vignette (tunnel vision in a build, wide open on the drop), grain, gamma, fade-in
    col = saturate((col * (2.51 * col + 0.03)) / (col * (2.43 * col + 0.59) + 0.14));
    float vin = 0.25 - 0.12 * u.tension + 0.1 * u.release, vout = 0.85 - 0.3 * u.tension + 0.15 * u.release;
    col *= 1.0 - (0.65 + 0.2 * u.tension - 0.25 * u.release) * smoothstep(vin, vout, length(d) * 1.2);
    col = mix(col, col * float3(0.9, 0.97, 1.1), 0.5 * u.minor * (1.0 - smoothstep(0.0, 0.45, luma(col))));   // minor: cooler shadows
    float gr = hash21(in.pos.xy + float2(fract(u.time * 7.13) * 1000.0, 0.0)) - 0.5;
    col += gr * 0.025 * (0.3 + col);
    col = pow(max(col, 0.0), float3(1.0 / 2.2));
    col *= u.fade;
    if (u.melt < 0.999) {                                        // the session opened on the desktop
        float w;
        float3 dk = meltDesktop(in.uv, col, u, desk, w);
        col = mix(col, dk, w);
    }
    return float4(col, 1.0);
}
