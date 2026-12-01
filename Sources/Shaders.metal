// Smoke & Mirrors: cellular-automata jukebox. Metal shaders, compiled at runtime.
// Override without rebuilding: copy this file to
//   ~/Library/Application Support/SmokeMirrors/Shaders.metal
// and edit it; it is loaded instead of the bundled copy on next start.
//
//   simStep           (compute)  one generation of an automaton, plus audio injection
//   simSeedFromImage  (compute)  seed an incoming automaton from what is on screen (the morph)
//   fcompose          (fragment) map grids to the screen, colour them, blend transitions, ghost trails
//   fpost             (fragment) bloom, chromatic aberration, flash, vignette, grain

#include <metal_stdlib>
using namespace metal;

// Kinds: 0 cyclic CA, 1 Life-like / Generations, 2 Gray-Scott reaction-diffusion, 3 elementary 1D
struct SimU {
    int kind, w, h, frame;
    float p0, p1, p2, p3;
    float bass, mid, high, beat;
    int nSplat, emit, reseed, mapping;
    float emitR, emitGain, emitWedge, density;
    float mirrors, rot, polarDir, scrAspect;
};

struct U {
    float time, dt, resX, resY;
    float bass, mid, high, level;
    float beat, sinceBeat, zoom, decay;
    float flash, hue, fade, screenMirror;
    float present, fbRot, trans, effect;
};

struct SceneP {
    float kind, mapping, mirrors, rot;
    float palette, simW, simH, polarDir;
    float stateCount, hueOff, pad0, pad1;
};

struct VOut {
    float4 pos [[position]];
    float2 uv;
};

vertex VOut vmain(uint vid [[vertex_id]]) {
    float2 p = float2(float((vid << 1) & 2), float(vid & 2));
    VOut o;
    o.pos = float4(p * 2.0 - 1.0, 0.0, 1.0);
    o.uv = float2(p.x, 1.0 - p.y);
    return o;
}

// ---------------------------------------------------------------- helpers
static inline uint pcg(uint v) {
    uint state = v * 747796405u + 2891336453u;
    uint word = ((state >> ((state >> 28u) + 4u)) ^ state) * 277803737u;
    return (word >> 22u) ^ word;
}

static inline float rnd(uint2 g, uint f, uint salt) {
    return float(pcg(g.x + pcg(g.y + pcg(f * 7u + salt)))) * 2.3283064e-10;
}

static inline float hash21(float2 p) {
    uint2 q = as_type<uint2>(int2(floor(p)));
    return float(pcg(q.x + pcg(q.y))) * 2.3283064e-10;
}

static inline float vnoise(float2 p) {
    float2 i = floor(p);
    float2 f = p - i;
    float2 u = f * f * (3.0 - 2.0 * f);
    return mix(mix(hash21(i), hash21(i + float2(1, 0)), u.x),
               mix(hash21(i + float2(0, 1)), hash21(i + float2(1, 1)), u.x), u.y);
}

static inline uint2 wrapc(int2 c, int w, int h) {
    return uint2((c.x % w + w) % w, (c.y % h + h) % h);
}

static inline float2 rot2(float2 v, float a) {
    float c = cos(a), s = sin(a);
    return float2(c * v.x - s * v.y, s * v.x + c * v.y);
}

// Inigo Quilez cosine palettes
static inline float3 pal(float t, int id) {
    float3 a = float3(0.5), b = float3(0.5), c = float3(1.0), d;
    switch (id % 7) {
        case 0: d = float3(0.00, 0.33, 0.67); break;                                   // spectrum
        case 1: d = float3(0.00, 0.10, 0.20); break;                                   // ember / teal
        case 2: d = float3(0.30, 0.20, 0.20); break;                                   // dusk
        case 3: c = float3(1.0, 1.0, 0.5); d = float3(0.80, 0.90, 0.30); break;        // acid
        case 4: c = float3(1.0, 0.7, 0.4); d = float3(0.00, 0.15, 0.20); break;        // vapor
        case 5: c = float3(2.0, 1.0, 0.0); d = float3(0.50, 0.20, 0.25); break;        // candy
        default: a = float3(0.8, 0.5, 0.4); b = float3(0.2, 0.4, 0.2);
                 c = float3(2.0, 1.0, 1.0); d = float3(0.00, 0.25, 0.25); break;       // copper
    }
    return a + b * cos(6.2831853 * (c * t + d));
}

static inline float2 screenP(float2 uv, constant U &u) {
    return float2((uv.x - 0.5) * (u.resX / u.resY), 0.5 - uv.y);   // y up, height = 1
}

// Fold the plane into N mirrored wedges.
static inline float2 kaleido(float2 p, float N, float rot) {
    float seg = 6.2831853 / max(N, 1.0);
    float a = atan2(p.y, p.x) + rot;
    float ka = a - seg * floor(a / seg);
    ka = abs(ka - 0.5 * seg);
    return length(p) * float2(cos(ka), sin(ka));
}

// ---------------------------------------------------------------- simulation
kernel void simStep(texture2d<float, access::read> src [[texture(0)]],
                    texture2d<float, access::write> dst [[texture(1)]],
                    constant SimU &s [[buffer(0)]],
                    constant float *spec [[buffer(1)]],
                    constant float4 *splats [[buffer(2)]],
                    uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= uint(s.w) || gid.y >= uint(s.h)) return;
    int2 g = int2(gid);
    uint f = uint(s.frame);
    float aspect = float(s.w) / float(s.h);
    float2 sp = float2(((float(g.x) + 0.5) / float(s.w) - 0.5) * aspect, 0.5 - (float(g.y) + 0.5) / float(s.h));
    float r0 = rnd(gid, f, 1u);

    if (s.reseed != 0) {
        float4 o = float4(0.0, 0.0, 0.0, 1.0);
        if (s.kind == 0) o.x = floor(r0 * s.p0);
        else if (s.kind == 1) o.x = r0 < s.density ? 1.0 : 0.0;
        else if (s.kind == 2) {
            bool on = rnd(gid / 6u, 7u, 3u) < 0.05;
            o.xy = on ? float2(0.5, 0.25 + 0.1 * r0) : float2(1.0, 0.0);
        } else o.x = (g.y == 0 && (r0 < 0.004 || g.x == s.w / 2)) ? 1.0 : 0.0;
        dst.write(o, gid);
        return;
    }

    // audio injection: kick splats + the spectrum ring
    bool inject = false;
    for (int i = 0; i < s.nSplat; i++) {
        float4 sl = splats[i];   // xy centre (sim height units), z radius, w fill probability
        if (length(sp - sl.xy) < sl.z && rnd(gid, f, 11u + uint(i)) < sl.w) inject = true;
    }
    if (s.emit != 0 && s.kind != 3) {
        if (abs(length(sp) - s.emitR) < 1.2 / float(s.h)) {
            float th = abs(atan2(sp.y, sp.x));
            float v = spec[int(clamp(th / s.emitWedge, 0.0, 1.0) * 63.0)];
            if (v > 0.35 && rnd(gid, f, 29u) < (v - 0.35) * s.emitGain) inject = true;
        }
    }

    float4 c = src.read(gid);
    float4 o = float4(0.0, 0.0, 0.0, 1.0);

    if (s.kind == 0) {
        // Cyclic CA: advance to the next colour when >= T neighbours already have it
        int N = max(int(s.p0), 2), T = int(s.p1), R = int(s.p2);
        bool vn = s.p3 > 0.5;
        int st = int(c.x + 0.5) % N;
        int nx = (st + 1) % N;
        int cnt = 0;
        for (int dy = -R; dy <= R; dy++) {
            for (int dx = -R; dx <= R; dx++) {
                if ((dx == 0 && dy == 0) || (vn && abs(dx) + abs(dy) > R)) continue;
                int ns = int(src.read(wrapc(g + int2(dx, dy), s.w, s.h)).x + 0.5) % N;
                cnt += (ns == nx) ? 1 : 0;
            }
        }
        int out = cnt >= T ? nx : st;
        if (inject) out = int(rnd(gid, f, 5u) * float(N));
        o.x = float(out);
        o.y = (out != st) ? 0.0 : min(c.y + 1.0, 250.0);          // generations since last change
    } else if (s.kind == 1) {
        // Life-like / Generations: S mask, B mask, C states (0 dead, 1 alive, 2.. dying)
        uint S = uint(s.p0), B = uint(s.p1);
        int C = max(int(s.p2), 2);
        int st = int(c.x + 0.5);
        if (st >= C) st = 0;
        int n = 0;
        for (int dy = -1; dy <= 1; dy++) {
            for (int dx = -1; dx <= 1; dx++) {
                if (dx == 0 && dy == 0) continue;
                n += (int(src.read(wrapc(g + int2(dx, dy), s.w, s.h)).x + 0.5) == 1) ? 1 : 0;
            }
        }
        int out;
        if (st == 0) out = ((B >> uint(n)) & 1u) ? 1 : 0;
        else if (st == 1) out = ((S >> uint(n)) & 1u) ? 1 : (C > 2 ? 2 : 0);
        else out = (st + 1 < C) ? st + 1 : 0;
        if (inject) out = 1;
        o.x = float(out);
        o.y = out == 1 ? 1.0 : c.y * (C > 2 ? 0.8 : 0.93);         // heat trail
    } else if (s.kind == 2) {
        // Gray-Scott (Karl Sims' formulation, 3x3 Laplacian, dt = 1)
        float2 lap = -c.xy;
        lap += 0.2 * (src.read(wrapc(g + int2(1, 0), s.w, s.h)).xy + src.read(wrapc(g + int2(-1, 0), s.w, s.h)).xy
                    + src.read(wrapc(g + int2(0, 1), s.w, s.h)).xy + src.read(wrapc(g + int2(0, -1), s.w, s.h)).xy);
        lap += 0.05 * (src.read(wrapc(g + int2(1, 1), s.w, s.h)).xy + src.read(wrapc(g + int2(-1, 1), s.w, s.h)).xy
                     + src.read(wrapc(g + int2(1, -1), s.w, s.h)).xy + src.read(wrapc(g + int2(-1, -1), s.w, s.h)).xy);
        float U = c.x, V = c.y;
        float uvv = U * V * V;
        U += 1.0 * lap.x - uvv + s.p0 * (1.0 - U);
        V += 0.5 * lap.y + uvv - (s.p0 + s.p1) * V;
        if (inject) { U = 0.5; V = 0.25 + 0.2 * rnd(gid, f, 9u); }
        o.xy = saturate(float2(U, V));
    } else {
        // Elementary CA: row 0 is the newest generation, older rows scroll down
        if (g.y == 0) {
            int rule = int(s.p0);
            int l = int(src.read(wrapc(g + int2(-1, 0), s.w, s.h)).x + 0.5);
            int m = int(c.x + 0.5);
            int rr = int(src.read(wrapc(g + int2(1, 0), s.w, s.h)).x + 0.5);
            int out = (rule >> ((l << 2) | (m << 1) | rr)) & 1;
            if (s.emit != 0) {   // the spectrum flips bits in the newest row
                float v = spec[int(float(g.x) / float(s.w) * 63.0)];
                if (v > 0.45 && rnd(gid, f, 41u) < (v - 0.45) * s.emitGain * 0.03) out = 1 - out;
            }
            if (inject) out = 1;
            o.x = float(out);
            o.y = s.p1;                                             // hue stamp at birth
        } else {
            o = src.read(uint2(g.x, g.y - 1));
        }
    }
    dst.write(o, gid);
}

// Seed a fresh grid from the picture currently on screen: each cell looks up where it will
// appear under its own mapping, so the new automaton starts out *as* the old image.
kernel void simSeedFromImage(texture2d<float, access::sample> img [[texture(0)]],
                             texture2d<float, access::write> dst [[texture(1)]],
                             constant SimU &s [[buffer(0)]],
                             uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= uint(s.w) || gid.y >= uint(s.h)) return;
    constexpr sampler ls(address::clamp_to_zero, filter::linear);
    float2 cu = (float2(gid) + 0.5) / float2(s.w, s.h);
    float2 p;
    if (s.kind == 3) {
        if (s.mapping == 2) {
            float seg = 6.2831853 / max(s.mirrors, 1.0);
            float a = seg * (0.5 + 0.5 * cu.x) - s.rot;
            float r = (s.polarDir > 0.0 ? cu.y : 1.0 - cu.y) * 0.95;
            p = r * float2(cos(a), sin(a));
        } else {
            p = float2(cu.x * 0.5 * s.scrAspect, 0.5 - cu.y);
        }
    } else {
        float2 sp = float2((cu.x - 0.5) * float(s.w) / float(s.h), 0.5 - cu.y);
        if (s.mapping == 1) {
            float seg = 6.2831853 / max(s.mirrors, 1.0);
            float a = 0.5 * seg + atan2(sp.y, sp.x) - s.rot;
            p = length(sp) * float2(cos(a), sin(a));
        } else {
            p = sp;
        }
    }
    float3 c = img.sample(ls, float2(p.x / s.scrAspect + 0.5, 0.5 - p.y)).rgb;
    float lum = dot(c, float3(0.3, 0.59, 0.11));
    float r = rnd(gid, uint(s.frame), 77u);
    float4 o = float4(0.0, 0.0, 0.0, 1.0);
    if (s.kind == 0) {
        o.x = floor(fract(lum * 2.2 + 0.08 * r) * max(s.p0, 2.0));
    } else if (s.kind == 1) {
        o.x = (lum > 0.28 && r < 0.85) ? 1.0 : 0.0;
        o.y = saturate(lum);
    } else if (s.kind == 2) {
        float m = max(smoothstep(0.08, 0.4, lum), r < 0.02 ? 1.0 : 0.0);   // plus a sprinkle of fresh spots
        o.xy = float2(1.0 - 0.5 * m, (0.22 + 0.06 * r) * m);
    } else {
        o.x = lum > 0.3 ? 1.0 : 0.0;
        o.y = s.p1;
    }
    dst.write(o, gid);
}

// ---------------------------------------------------------------- colouring one scene
static inline float alive(float v) { return (v > 0.5 && v < 1.5) ? 1.0 : 0.0; }

static float3 sceneColor(constant SceneP &sc, texture2d<float> sim, float2 pz, float hue, float aspect) {
    constexpr sampler sn(address::repeat, filter::nearest);
    constexpr sampler sl(address::repeat, filter::linear);
    int kind = int(sc.kind + 0.5), mapping = int(sc.mapping + 0.5), pid = int(sc.palette + 0.5);
    float simAspect = sc.simW / sc.simH;
    hue += sc.hueOff;

    float2 suv;
    bool outside = false;
    if (kind == 3 && mapping == 0) {                       // waterfall (1D rules), mirrored left/right
        suv = float2(abs(pz.x) / (0.5 * aspect), clamp(0.5 - pz.y, 0.0, 0.999));
        outside = abs(pz.y) > 0.5;
    } else if (mapping == 2) {                             // polar tunnel (1D rules)
        float seg = 6.2831853 / max(sc.mirrors, 1.0);
        float t = fract((atan2(pz.y, pz.x) + sc.rot) / seg);
        float r = length(pz) / 0.95;
        outside = r > 1.0;
        float y = sc.polarDir > 0.0 ? r : 1.0 - r;
        suv = float2(abs(t * 2.0 - 1.0), clamp(y, 0.0, 0.999));
    } else {
        float2 sp = mapping == 1 ? kaleido(pz, sc.mirrors, sc.rot) : pz;
        suv = float2(sp.x / simAspect + 0.5, 0.5 - sp.y);
    }

    float4 s = kind == 2 ? sim.sample(sl, suv) : sim.sample(sn, suv);
    float3 col = float3(0.0);
    if (kind == 0) {
        float N = max(sc.stateCount, 2.0);
        float ramp = (s.x + 1.0) / N;                      // dark tail -> bright leading edge
        float front = exp(-s.y * 1.2);                     // cells that just advanced
        col = pal(0.35 * s.x / N + hue, pid) * (0.05 + 0.8 * pow(ramp, 1.4) + 0.35 * front * ramp);
    } else if (kind == 1) {
        float C = max(sc.stateCount, 2.0);
        int st = int(s.x + 0.5);
        if (st == 1) {                                     // outline blobs: interior cells stay dim
            float2 tx = 1.0 / float2(sc.simW, sc.simH);
            float n4 = alive(sim.sample(sn, suv + float2(tx.x, 0.0)).x) + alive(sim.sample(sn, suv - float2(tx.x, 0.0)).x)
                     + alive(sim.sample(sn, suv + float2(0.0, tx.y)).x) + alive(sim.sample(sn, suv - float2(0.0, tx.y)).x);
            col = mix(mix(pal(hue, pid), float3(1.0), 0.25) * 1.25, pal(hue + 0.3, pid) * 0.2, step(3.5, n4));
        }
        else if (st >= 2) col = pal(hue + 0.12 + 0.5 * s.x / C, pid) * (1.0 - s.x / C) * 0.9;
        else col = pal(hue + 0.55, pid) * pow(s.y, 1.6) * 0.55;
    } else if (kind == 2) {
        float2 tx = 1.0 / float2(sc.simW, sc.simH);
        float vx = sim.sample(sl, suv + float2(tx.x, 0.0)).y - sim.sample(sl, suv - float2(tx.x, 0.0)).y;
        float vy = sim.sample(sl, suv - float2(0.0, tx.y)).y - sim.sample(sl, suv + float2(0.0, tx.y)).y;
        float3 n = normalize(float3(-vx * 8.0, -vy * 8.0, 1.0));
        float3 L = normalize(float3(-0.5, 0.6, 0.65));
        float diff = max(dot(n, L), 0.0);
        float spc = pow(max(dot(reflect(-L, n), float3(0.0, 0.0, 1.0)), 0.0), 24.0);
        float m = smoothstep(0.06, 0.32, s.y);
        col = pal(s.y * 1.6 + hue, pid) * m * (0.25 + 0.95 * diff) + spc * m * 0.7;
    } else {
        if (s.x > 0.5) {
            float2 tx = 1.0 / float2(sc.simW, sc.simH);
            float n4 = alive(sim.sample(sn, suv + float2(tx.x, 0.0)).x) + alive(sim.sample(sn, suv - float2(tx.x, 0.0)).x)
                     + alive(sim.sample(sn, suv + float2(0.0, tx.y)).x) + alive(sim.sample(sn, suv - float2(0.0, tx.y)).x);
            float bright = mix(1.6, 0.4, suv.y) * mix(1.0, 0.22, step(3.5, n4));
            col = pal(s.y + sc.hueOff + suv.y * 0.35, pid) * bright;
        }
    }
    return outside ? float3(0.0) : col;
}

// ---------------------------------------------------------------- compose: grids -> picture, transitions, trails
fragment float4 fcompose(VOut in [[stage_in]],
                         constant U &u [[buffer(0)]],
                         constant SceneP &A [[buffer(1)]],
                         constant SceneP &B [[buffer(2)]],
                         texture2d<float> simA [[texture(0)]],
                         texture2d<float> simB [[texture(1)]],
                         texture2d<float> prev [[texture(2)]]) {
    constexpr sampler fs(address::clamp_to_zero, filter::linear);
    float aspect = u.resX / u.resY;
    float2 p = screenP(in.uv, u);
    float2 pz = p * (1.0 - 0.035 * u.bass - 0.05 * u.beat);
    float3 col;

    if (u.trans < 0.0) {
        col = sceneColor(A, simA, pz, u.hue, aspect);
    } else {
        // Transitions. e: eased progress; mask 0 = outgoing, 1 = incoming; edge: glowing seam
        float e = smoothstep(0.0, 1.0, u.trans);
        float d = length(p) / 0.95;
        float ang = atan2(p.y, p.x);
        float2 pa = pz, pb = pz;
        float mask = e, edge = 0.0;
        int fx = int(u.effect + 0.5);
        if (fx == 5) {                                           // Vortex: old twists down the drain, new unwinds out
            pa = rot2(pz, e * e * 6.0 * (1.2 - d)) * (1.0 + 2.0 * e * e);
            pb = rot2(pz, -(1.0 - e) * (1.0 - e) * 6.0 * (1.2 - d)) * (1.0 + 2.5 * (1.0 - e) * (1.0 - e));
        } else if (fx == 6) {                                    // Melt: columns of the old screen slide away
            float colN = floor((p.x + aspect) * 48.0);
            float off = max(0.0, e * 1.7 - hash21(float2(colN, 3.0)) * 0.6) * 1.2;
            pa = pz + float2(0.0, off);
            float top = p.y + off - 0.5;
            mask = smoothstep(-0.004, 0.004, top);
            edge = exp(-abs(top) * 80.0) * step(0.001, off);
        } else if (fx == 7) {                                    // Glitch: horizontal slices flip with jitter
            float band = floor((p.y + 0.5) * 28.0);
            float hb = hash21(float2(band, 7.0));
            float h = hash21(float2(band, floor(u.time * 14.0)));
            mask = step(hb, e * 1.05);
            float jit = (h - 0.5) * 0.3 * sin(e * M_PI_F);
            pa.x += jit;
            pb.x -= jit * 0.5;
            edge = step(abs(hb - e * 1.05), 0.04) * 0.35 * step(0.5, h);
        }
        float3 ca = sceneColor(A, simA, pa, u.hue, aspect);
        float3 cb = sceneColor(B, simB, pb, u.hue, aspect);
        float g = e * 1.12 - 0.06;                               // threshold sweep with soft ends
        if (fx == 0) {                                           // Pixel Dissolve
            float n = hash21(floor(in.uv * float2(u.resX, u.resY) / 8.0)) * 0.7 + vnoise(p * 6.0) * 0.3;
            mask = smoothstep(n - 0.03, n + 0.03, g);
            edge = exp(-abs(n - g) * 45.0);
        } else if (fx == 1) {                                    // Iris
            mask = 1.0 - smoothstep(g * 1.1 - 0.03, g * 1.1, d);
            edge = exp(-abs(d - g * 1.1) * 50.0);
        } else if (fx == 2) {                                    // Shards: kaleidoscope wedges flip one by one
            float wi = floor((ang + M_PI_F) / 6.2831853 * 14.0);
            float h = hash21(float2(wi, 1.0)) * 0.7 + d * 0.3;
            mask = smoothstep(h - 0.02, h + 0.02, g);
            edge = exp(-abs(h - g) * 60.0);
        } else if (fx == 3) {                                    // Spiral
            float th = fract(ang / 6.2831853 + d * 1.5) * 0.6 + d * 0.4;
            mask = smoothstep(th - 0.03, th + 0.03, g);
            edge = exp(-abs(th - g) * 50.0);
        } else if (fx == 4) {                                    // Luma Burn: the dark parts of the old picture go first
            float lum = saturate(dot(ca, float3(0.3, 0.59, 0.11)) * 1.4);
            mask = smoothstep(lum - 0.06, lum + 0.06, g);
            edge = exp(-abs(lum - g) * 30.0) * step(0.02, lum);
        }
        edge *= sin(e * M_PI_F);
        col = mix(ca, cb, mask) + pal(u.hue + B.hueOff + 0.5, int(B.palette + 0.5)) * edge * 0.9;
    }

    // ghost trails: last frame, zoomed outward (harder on kicks) and twisted
    float2 q = rot2(p * u.zoom, u.fbRot);
    float3 fb = prev.sample(fs, float2(q.x / aspect + 0.5, 0.5 - q.y)).rgb * u.decay;
    col = max(col, fb);
    return float4(col, 1.0);
}

// ---------------------------------------------------------------- post
fragment float4 fpost(VOut in [[stage_in]],
                      constant U &u [[buffer(0)]],
                      constant SceneP &A [[buffer(1)]],
                      texture2d<float> src [[texture(0)]]) {
    constexpr sampler ls(address::clamp_to_edge, filter::linear);
    float2 uv = in.uv;
    if (u.screenMirror > 0.5) uv.x = 1.0 - uv.x;
    float2 d = uv - 0.5;

    float ca = 0.002 + 0.010 * u.beat + 0.004 * u.high;
    float3 col;
    col.r = src.sample(ls, uv - d * ca).r;
    col.g = src.sample(ls, uv).g;
    col.b = src.sample(ls, uv + d * ca).b;

    float2 px = 1.0 / float2(u.resX, u.resY);
    float3 bloom = float3(0.0);
    for (int i = 0; i < 8; i++) {
        float an = float(i) * 0.7853982 + 0.39;
        float2 o = float2(cos(an), sin(an));
        bloom += max(src.sample(ls, uv + o * px * 6.0).rgb - 0.45, 0.0);
        bloom += max(src.sample(ls, uv + o * px * 16.0).rgb - 0.45, 0.0) * 0.7;
    }
    col += bloom * (0.07 + 0.06 * u.beat);
    col += pal(u.hue + A.hueOff + 0.5, int(A.palette + 0.5)) * u.flash * 0.10;

    col *= 1.0 - 0.6 * smoothstep(0.3, 0.9, length(d) * 1.25);
    col = 1.0 - exp(-col * 1.25);
    float gr = hash21(in.pos.xy + float2(fract(u.time * 7.13) * 1000.0, 0.0)) - 0.5;
    col += gr * 0.02;
    col *= u.fade;
    return float4(max(col, 0.0), 1.0);
}
