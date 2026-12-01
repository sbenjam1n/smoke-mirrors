import Foundation
import Metal
import MetalKit
import QuartzCore
import ImageIO
import simd

// The three structs below must match U / SceneP / SimU in Shaders.metal (all 4-byte scalars, no padding).
struct Uniforms {
    var time: Float = 0, dt: Float = 1.0 / 60, resX: Float = 1, resY: Float = 1
    var bass: Float = 0, mid: Float = 0, high: Float = 0, level: Float = 0
    var beat: Float = 0, sinceBeat: Float = 10, zoom: Float = 1, decay: Float = 0.8
    var flash: Float = 0, hue: Float = 0, fade: Float = 0, screenMirror: Float = 0
    var present: Float = 0, fbRot: Float = 0, trans: Float = -1, effect: Float = 0
}

struct SceneParams {
    var kind: Float = 0, mapping: Float = 0, mirrors: Float = 6, rot: Float = 0
    var palette: Float = 0, simW: Float = 1, simH: Float = 1, polarDir: Float = 1
    var stateCount: Float = 2, hueOff: Float = 0, pad0: Float = 0, pad1: Float = 0
}

struct SimUniforms {
    var kind: Int32 = 0, w: Int32 = 1, h: Int32 = 1, frame: Int32 = 0
    var p0: Float = 0, p1: Float = 0, p2: Float = 0, p3: Float = 0
    var bass: Float = 0, mid: Float = 0, high: Float = 0, beat: Float = 0
    var nSplat: Int32 = 0, emit: Int32 = 0, reseed: Int32 = 0, mapping: Int32 = 0
    var emitR: Float = 0.2, emitGain: Float = 0.5, emitWedge: Float = .pi, density: Float = 0.3
    var mirrors: Float = 6, rot: Float = 0, polarDir: Float = 1, scrAspect: Float = 1.6
}

// MARK: - The automata

enum Kind: Int32, CaseIterable { case cyclic = 0, generations = 1, grayScott = 2, elementary = 3 }

struct Preset {
    let kind: Kind
    let name: String
    let p: SIMD4<Float>
    let speed: Float          // generations per frame at moderate bass
    var density: Float = 0.3  // initial soup density (Life-likes)
}

enum Catalog {
    static func mask(_ digits: String) -> Float {
        Float(digits.compactMap { $0.wholeNumberValue }.reduce(0) { $0 | (1 << $1) })
    }
    static func gen(_ name: String, s: String, b: String, c: Float, density: Float = 0.3, speed: Float = 0.5) -> Preset {
        Preset(kind: .generations, name: name, p: SIMD4(mask(s), mask(b), c, 0), speed: speed, density: density)
    }
    static func cyc(_ name: String, n: Float, t: Float, r: Float, vonNeumann: Bool, speed: Float) -> Preset {
        Preset(kind: .cyclic, name: name, p: SIMD4(n, t, r, vonNeumann ? 1 : 0), speed: speed)
    }
    static func gs(_ name: String, f: Float, k: Float) -> Preset {
        Preset(kind: .grayScott, name: name, p: SIMD4(f, k, 0, 0), speed: 10)
    }

    // Cyclic CA presets (Fisch, Gravner & Griffeath / Mirek's Cellebration names)
    static let cyclic: [Preset] = [
        cyc("313", n: 3, t: 3, r: 1, vonNeumann: false, speed: 0.3),
        cyc("Perfect Spirals", n: 4, t: 3, r: 1, vonNeumann: false, speed: 0.35),
        cyc("Cyclic Spirals", n: 8, t: 5, r: 3, vonNeumann: false, speed: 0.6),
        cyc("Turbulent Phase", n: 8, t: 5, r: 2, vonNeumann: false, speed: 0.6),
        cyc("Demons", n: 14, t: 1, r: 1, vonNeumann: true, speed: 1.0),
        cyc("Stripes", n: 5, t: 4, r: 3, vonNeumann: true, speed: 0.5),
        cyc("Maps", n: 5, t: 3, r: 2, vonNeumann: true, speed: 0.5),
    ]
    // Life-like (C = 2) and Generations rules, S/B/C
    static let generations: [Preset] = [
        gen("Life", s: "23", b: "3", c: 2, density: 0.35),
        gen("HighLife", s: "23", b: "36", c: 2, density: 0.35),
        gen("Day & Night", s: "34678", b: "3678", c: 2, density: 0.5),
        gen("Diamoeba", s: "5678", b: "35678", c: 2, density: 0.48),
        gen("Anneal", s: "35678", b: "4678", c: 2, density: 0.5),
        gen("Coral", s: "45678", b: "3", c: 2, density: 0.3),
        gen("Maze", s: "12345", b: "3", c: 2, density: 0.25),
        gen("Brian's Brain", s: "", b: "2", c: 3, density: 0.2),
        gen("Star Wars", s: "345", b: "2", c: 4, density: 0.25),
        gen("Frogs", s: "12", b: "34", c: 3, density: 0.3),
        gen("Spirals", s: "2", b: "234", c: 5, density: 0.2),
        gen("Fireworks", s: "2", b: "13", c: 21, density: 0.02),
        gen("Bloomerang", s: "234", b: "34678", c: 24, density: 0.15),
        gen("Belzhab", s: "23", b: "23", c: 8, density: 0.25),
        gen("Lava", s: "12345", b: "45678", c: 8, density: 0.35),
        gen("Sticks", s: "3456", b: "2", c: 6, density: 0.2),
    ]
    // Gray-Scott feed / kill
    static let grayScott: [Preset] = [
        gs("Coral", f: 0.0545, k: 0.062),
        gs("Mitosis", f: 0.0367, k: 0.0649),
        gs("Labyrinth", f: 0.029, k: 0.057),
        gs("Worms", f: 0.078, k: 0.061),
        gs("Holes", f: 0.039, k: 0.058),
        gs("Moving Spots", f: 0.014, k: 0.054),
    ]
    static let elementary: [Preset] = [30, 45, 73, 90, 105, 110, 122, 126, 150, 18, 57, 62, 129, 137, 146, 161, 182, 193, 225]
        .map { Preset(kind: .elementary, name: "Rule \($0)", p: SIMD4(Float($0), 0, 0, 0), speed: 0.5) }

    static func list(_ k: Kind) -> [Preset] {
        switch k {
        case .cyclic: return cyclic
        case .generations: return generations
        case .grayScott: return grayScott
        case .elementary: return elementary
        }
    }
    static func find(_ k: Kind, _ name: String) -> Preset { list(k).first { $0.name == name } ?? list(k)[0] }

    static let effects = ["Pixel Dissolve", "Iris", "Shards", "Spiral", "Luma Burn", "Vortex", "Melt", "Glitch"]
}

struct SceneState {
    var preset: Preset
    var mapping = 0          // 0 flat (waterfall for 1D), 1 kaleidoscope, 2 polar tunnel
    var mirrors: Float = 6
    var palette = 0
    var polarDir: Float = 1
    var emit = true
    var hueOff: Float = 0

    var simH: Int { preset.kind == .elementary ? 160 : 320 }
    func simW(aspect: Float) -> Int { preset.kind == .elementary ? 128 : Int((Float(simH) * aspect).rounded()) }

    static func make(_ p: Preset) -> SceneState {
        var s = SceneState(preset: p)
        s.palette = Int.random(in: 0..<7)
        s.hueOff = Float.random(in: 0..<1)
        if p.kind == .elementary {
            s.mapping = Float.random(in: 0..<1) < 0.6 ? 2 : 0      // polar tunnel or waterfall
            s.mirrors = [1, 2, 3].randomElement()!
            s.polarDir = Bool.random() ? 1 : -1
        } else {
            s.mapping = Float.random(in: 0..<1) < 0.4 ? 0 : 1
            s.mirrors = [4, 6, 8, 10, 12].randomElement()!
            s.emit = Float.random(in: 0..<1) < 0.75
        }
        return s
    }

    var ghost: Float {                                               // per-family trail persistence
        switch preset.kind {
        case .cyclic: return 0
        case .generations: return 0.8
        case .grayScott: return 0.55
        case .elementary: return 0.7
        }
    }
}

/// One running automaton: its scene plus per-frame simulation bookkeeping.
struct Slot {
    var scene: SceneState
    var simW: Int, simH: Int
    var stepAcc: Float = 0
    var steps = 0
    var reseed = true
    var rot: Float = 0
    var splats: [SIMD4<Float>] = []
    var simFrame: Int32 = 0
    var beats = 0
    var lastMutation: Double = 0

    init(_ scene: SceneState, aspect: Float, now: Double) {
        self.scene = scene
        simH = scene.simH
        simW = scene.simW(aspect: aspect)
        rot = Float.random(in: 0..<6.283)
        lastMutation = now
    }
}

// MARK: - GPU context

final class GPU {
    let device: MTLDevice
    let queue: MTLCommandQueue
    let simPSO: MTLComputePipelineState
    let seedPSO: MTLComputePipelineState
    let composePSO: MTLRenderPipelineState
    let postPSO: MTLRenderPipelineState

    static func shaderSource() throws -> String {
        let fm = FileManager.default
        let override = fm.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/SmokeMirrors/Shaders.metal")
        if fm.fileExists(atPath: override.path) { return try String(contentsOf: override, encoding: .utf8) }
        if let url = Bundle.main.url(forResource: "Shaders", withExtension: "metal") {
            return try String(contentsOf: url, encoding: .utf8)
        }
        let besideBinary = URL(fileURLWithPath: CommandLine.arguments[0])
            .deletingLastPathComponent().appendingPathComponent("Shaders.metal")
        return try String(contentsOf: besideBinary, encoding: .utf8)
    }

    init(preferDiscrete: Bool) throws {
        let all = MTLCopyAllDevices().filter { !$0.isHeadless }
        // Default to the integrated GPU so an Intel MacBook doesn't spin up the discrete one.
        guard let dev = all.first(where: { $0.isLowPower != preferDiscrete }) ?? all.first ?? MTLCreateSystemDefaultDevice()
        else { throw NSError(domain: "SmokeMirrors", code: 1, userInfo: [NSLocalizedDescriptionKey: "no Metal device"]) }
        device = dev
        queue = dev.makeCommandQueue()!
        let opts = MTLCompileOptions()
        opts.fastMathEnabled = true
        let lib = try dev.makeLibrary(source: try GPU.shaderSource(), options: opts)
        simPSO = try dev.makeComputePipelineState(function: lib.makeFunction(name: "simStep")!)
        seedPSO = try dev.makeComputePipelineState(function: lib.makeFunction(name: "simSeedFromImage")!)
        func pso(_ frag: String, _ fmt: MTLPixelFormat) throws -> MTLRenderPipelineState {
            let d = MTLRenderPipelineDescriptor()
            d.vertexFunction = lib.makeFunction(name: "vmain")
            d.fragmentFunction = lib.makeFunction(name: frag)
            d.colorAttachments[0].pixelFormat = fmt
            return try dev.makeRenderPipelineState(descriptor: d)
        }
        composePSO = try pso("fcompose", .rgba16Float)
        postPSO = try pso("fpost", .bgra8Unorm)
    }
}

// MARK: - Conductor: audio analysis + the director that sequences automata to the music

final class Conductor {
    let ring = SampleRing()
    lazy var analyzer = Analyzer(ring: ring)
    private(set) var u = Uniforms()
    private(set) var spectrum = [Float](repeating: 0, count: Analyzer.bandCount)
    private(set) var frameIndex = 0
    private(set) var cur: Slot
    private(set) var inc: Slot?                  // incoming automaton during a transition
    private(set) var seedIncoming = false        // World must seed `inc` from the screen image
    private(set) var swapPending = false         // World must swap its grids (transition finished)
    var autoDirect = true
    var sceneBeats = 32
    var onSceneChange: ((String) -> Void)?
    private var aspect: Float = 1.6

    private var last: Double = -1, start: Double = 0
    private var lastOnset: Double = -100, sceneStart: Double = 0
    private var beatPeriod: Double = 0.5
    private var dir: Float = 1
    private var transStart: Double = 0, transDur: Double = 3
    private var lastEffect = -1
    private var kindBag: [Kind] = []
    private var presetBags: [Kind: [Preset]] = [:]

    init() { cur = Slot(SceneState.make(Catalog.cyclic[0]), aspect: 1.6, now: 0) }

    var sceneName: String { cur.scene.preset.name }

    func reset(now: Double, aspect: Float) {
        self.aspect = aspect
        start = now; last = -1; lastOnset = -100; sceneStart = now
        u = Uniforms()
        u.hue = Float.random(in: 0..<1)
        dir = Bool.random() ? 1 : -1
        for i in spectrum.indices { spectrum[i] = 0 }
        analyzer.reset()
        inc = nil; seedIncoming = false; swapPending = false
        cur = Slot(drawScene(), aspect: aspect, now: now)
        announce(cur.scene, via: nil)
    }

    /// Shuffle bags: every family comes round evenly, every preset before any repeats.
    private func drawScene() -> SceneState {
        let now = cur.scene.preset.kind
        if kindBag.isEmpty { kindBag = Kind.allCases.shuffled() }
        if kindBag.last == now {                                     // never the same family twice in a row
            if kindBag.count > 1 { kindBag.swapAt(0, kindBag.count - 1) }
            else { kindBag = Kind.allCases.filter { $0 != now }.shuffled() + kindBag }
        }
        let k = kindBag.removeLast()
        var bag = presetBags[k] ?? []
        if bag.isEmpty { bag = Catalog.list(k).shuffled() }
        var p = bag.removeLast()
        if p.name == cur.scene.preset.name && p.kind == cur.scene.preset.kind, let q = bag.popLast() {
            bag.insert(p, at: 0); p = q
        }
        presetBags[k] = bag
        return SceneState.make(p)
    }

    private func announce(_ s: SceneState, via effect: Int?) {
        let layout = s.preset.kind == .elementary ? ["waterfall", "kaleidoscope", "tunnel"][s.mapping]
                                                  : ["flat", "kaleidoscope", "tunnel"][s.mapping]
        let msg = effect.map { "\(s.preset.name) (\(layout)) via \(Catalog.effects[$0])" } ?? "\(s.preset.name) (\(layout))"
        NSLog("SmokeMirrors: %@", msg)
        onSceneChange?(msg)
    }

    // MARK: director controls

    func force(_ s: SceneState, now: Double) {
        inc = nil; seedIncoming = false; swapPending = false
        cur = Slot(s, aspect: aspect, now: now)
        sceneStart = now
    }

    /// Morph into `next` (or the next scene from the bags) using `effect` (or a random one).
    func beginTransition(now: Double, to next: SceneState? = nil, effect: Int? = nil) {
        guard inc == nil, !swapPending else { return }
        let s = next ?? drawScene()
        var slot = Slot(s, aspect: aspect, now: now)
        slot.reseed = false                                  // seeded from the screen instead
        inc = slot
        seedIncoming = true
        transStart = now
        let recentBeats = now - lastOnset < 3
        transDur = recentBeats ? min(max(8 * beatPeriod, 2.5), 6) : 4
        var fx = effect ?? Int.random(in: 0..<Catalog.effects.count)
        while effect == nil && fx == lastEffect { fx = Int.random(in: 0..<Catalog.effects.count) }
        lastEffect = fx
        u.effect = Float(fx)
        u.flash = 0.6
        announce(s, via: fx)
    }

    func skip() { beginTransition(now: last >= 0 ? last : CACurrentMediaTime()) }
    func mutateNow() { if inc == nil { mutate(last) } }

    /// Swap the rule on the live grid: the old pattern gets re-interpreted by the new physics.
    private func mutate(_ now: Double) {
        cur.lastMutation = now
        let list = Catalog.list(cur.scene.preset.kind)
        var p = list.randomElement()!
        while list.count > 1 && p.name == cur.scene.preset.name { p = list.randomElement()! }
        cur.scene.preset = p
        cur.scene.hueOff += Float.random(in: 0.2...0.5)
        if cur.scene.mapping == 1 { cur.scene.mirrors = [4, 6, 8, 10, 12].randomElement()! }
        if cur.scene.mapping == 2 { cur.scene.mirrors = [1, 2, 3].randomElement()! }
        dir = -dir
        u.flash = 1
        announce(cur.scene, via: nil)
    }

    private func splats(for s: Slot) -> [SIMD4<Float>] {
        var out: [SIMD4<Float>] = []
        for _ in 0..<(u.bass > 0.6 ? 2 : 1) {
            var x: Float, y: Float
            if s.scene.preset.kind == .elementary {
                x = Float.random(in: -0.45...0.45) * Float(s.simW) / Float(s.simH); y = 0.5
            } else if s.scene.mapping == 1 {
                let r = Float.random(in: 0.05...0.7), th = Float.random(in: 0...(Float.pi / s.scene.mirrors))
                x = r * cos(th); y = r * sin(th)
            } else {
                x = Float.random(in: -0.45...0.45) * aspect; y = Float.random(in: -0.4...0.4)
            }
            out.append(SIMD4(x, y, 0.025 + 0.05 * u.bass, s.scene.preset.kind == .elementary ? 0.12 : 0.5))
        }
        return out
    }

    private func advance(_ s: inout Slot, _ fdt: Float) {
        let k60 = fdt * 60
        s.stepAcc += s.scene.preset.speed * (0.35 + 1.6 * u.bass) * k60
        if s.reseed { s.stepAcc = 0 }
        s.steps = min(Int(s.stepAcc), 24)
        s.stepAcc -= Float(s.steps)
        s.rot += fdt * (0.02 + 0.25 * u.mid) * dir
    }

    /// Idempotent within a frame, so several screens can call it.
    func update(now: Double) {
        if last >= 0 && now - last < 0.004 { return }
        let dt = last < 0 ? 1.0 / 60 : min(max(now - last, 1.0 / 240), 0.1)
        last = now
        frameIndex += 1
        let f = analyzer.analyze(dt: dt, now: now)
        let fdt = Float(dt)
        func follow(_ c: Float, _ target: Float, _ up: Float, _ down: Float) -> Float {
            c + (target - c) * (1 - exp(-(target > c ? up : down) * fdt))
        }
        u.bass = follow(u.bass, f.bass, 30, 5)
        u.mid = follow(u.mid, f.mid, 20, 4)
        u.high = follow(u.high, f.high, 30, 6)
        u.level = follow(u.level, f.level, 10, 2)
        u.present = follow(u.present, f.present ? 1 : 0, 2, 0.3)
        let bands = analyzer.bands
        for i in spectrum.indices { spectrum[i] = follow(spectrum[i], bands[i], 35, 7) }

        if f.onset {
            u.beat = 1; u.sinceBeat = 0
            let gap = now - lastOnset
            if gap > 0.25 && gap < 1.0 { beatPeriod = beatPeriod * 0.8 + gap * 0.2 }
            lastOnset = now
            cur.beats += 1
            cur.splats += splats(for: cur)
            cur.stepAcc += min(2 * cur.scene.preset.speed, 6)            // kicks make time leap
            if inc != nil { inc!.splats += splats(for: inc!); inc!.stepAcc += min(2 * inc!.scene.preset.speed, 6) }
            if autoDirect && inc == nil {
                if cur.beats >= sceneBeats { beginTransition(now: now) }
                else if cur.beats % (cur.scene.preset.kind == .elementary ? 8 : 16) == 0 { mutate(now) }
            }
        }
        if autoDirect && inc == nil && now - lastOnset > 4 {
            if now - cur.lastMutation > 12 { mutate(now) }
            if now - sceneStart > 30 { beginTransition(now: now) }
        }
        u.beat *= exp(-fdt * 4.5)
        u.sinceBeat += fdt
        u.flash *= exp(-fdt * 2.5)

        // transition progress; hand over once the incoming grid has been seeded and the time is up
        if let incoming = inc {
            let tp = (now - transStart) / transDur
            if tp >= 1 && !seedIncoming {
                cur = incoming; inc = nil; swapPending = true
                sceneStart = now; u.trans = -1
            } else {
                u.trans = Float(min(max(tp, 0), 1))
            }
        } else {
            u.trans = -1
        }

        advance(&cur, fdt)
        if inc != nil { advance(&inc!, fdt) }

        let k60 = fdt * 60
        u.fbRot = dir * (0.001 + 0.004 * u.mid) * k60
        u.zoom = pow(0.998 - 0.008 * u.beat, k60)
        let ghost = inc.map { cur.scene.ghost + (($0.scene.ghost - cur.scene.ghost) * max(u.trans, 0)) } ?? cur.scene.ghost
        u.decay = pow(ghost, k60)
        u.hue = (u.hue + fdt * (0.01 + 0.03 * u.mid)).truncatingRemainder(dividingBy: 1)
        u.time = Float(now - start)
        u.dt = fdt
        u.fade = min(1, Float((now - start) / 2.0))
    }

    // MARK: data for the GPU

    func sceneParams(_ s: Slot) -> SceneParams {
        var p = SceneParams()
        p.kind = Float(s.scene.preset.kind.rawValue)
        p.mapping = Float(s.scene.mapping)
        p.mirrors = s.scene.mirrors
        p.rot = s.rot
        p.palette = Float(s.scene.palette)
        p.simW = Float(s.simW); p.simH = Float(s.simH)
        p.polarDir = s.scene.polarDir
        switch s.scene.preset.kind {
        case .cyclic: p.stateCount = s.scene.preset.p.x
        case .generations: p.stateCount = s.scene.preset.p.z
        default: p.stateCount = 0
        }
        p.hueOff = s.scene.hueOff
        return p
    }

    func simUniforms(_ slot: Slot) -> SimUniforms {
        var s = SimUniforms()
        let sc = slot.scene, p = sc.preset.p
        s.kind = sc.preset.kind.rawValue
        s.w = Int32(slot.simW); s.h = Int32(slot.simH); s.frame = slot.simFrame
        s.p0 = p.x; s.p1 = p.y; s.p2 = p.z; s.p3 = p.w
        if sc.preset.kind == .elementary { s.p1 = u.hue }
        s.bass = u.bass; s.mid = u.mid; s.high = u.high; s.beat = u.beat
        s.emitR = sc.mapping == 1 ? 0.10 + 0.10 * u.bass : 0.18 + 0.12 * u.bass
        s.emitWedge = sc.mapping == 1 ? .pi / sc.mirrors : .pi
        switch sc.preset.kind {
        case .cyclic: s.emitGain = 0.4
        case .generations: s.emitGain = 0.5
        case .grayScott: s.emitGain = 0.35
        case .elementary: s.emitGain = 1.0
        }
        s.density = sc.preset.density
        s.mapping = Int32(sc.mapping)
        s.mirrors = sc.mirrors
        s.rot = slot.rot
        s.polarDir = sc.polarDir
        s.scrAspect = aspect
        return s
    }

    func consume(incoming: Bool, steps: Int) {
        func clear(_ s: inout Slot) { s.reseed = false; s.splats.removeAll(); s.simFrame &+= Int32(max(steps, 1)) }
        if incoming { if inc != nil { clear(&inc!) } } else { clear(&cur) }
    }
    func ackSeed() { seedIncoming = false }
    func ackSwap() { swapPending = false }
}

// MARK: - World: the simulation grids (current + incoming), stepped once per frame

final class SimGrid {
    private(set) var tex: [MTLTexture] = []
    var cur = 0
    var texture: MTLTexture? { tex.isEmpty ? nil : tex[cur] }
    var read: MTLTexture { tex[cur] }
    var write: MTLTexture { tex[1 - cur] }

    /// Returns true if the grid had to be (re)allocated.
    func ensure(_ device: MTLDevice, _ w: Int, _ h: Int) -> Bool {
        if tex.count == 2, tex[0].width == w, tex[0].height == h { return false }
        // two channels are all any automaton needs; RG halves the memory traffic of RGBA
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rg32Float, width: w, height: h, mipmapped: false)
        d.usage = [.shaderRead, .shaderWrite]
        d.storageMode = .private
        tex = [device.makeTexture(descriptor: d)!, device.makeTexture(descriptor: d)!]
        cur = 0
        return true
    }
}

final class World {
    let gpu: GPU
    private(set) var a = SimGrid()   // current
    private(set) var b = SimGrid()   // incoming
    private var lastFrame = -1
    private var zeroSplats = [SIMD4<Float>](repeating: .zero, count: 8)

    init(gpu: GPU) { self.gpu = gpu }

    func advance(_ cmd: MTLCommandBuffer, _ c: Conductor, seedImage: MTLTexture?) {
        guard c.frameIndex != lastFrame else { return }
        lastFrame = c.frameIndex
        if c.swapPending { swap(&a, &b); c.ackSwap() }
        guard let enc = cmd.makeComputeCommandEncoder() else { return }
        step(enc, a, c.cur, c, incoming: false)
        if let inc = c.inc {
            if c.seedIncoming {
                _ = b.ensure(gpu.device, inc.simW, inc.simH)
                var su = c.simUniforms(inc)
                if let img = seedImage {
                    enc.setComputePipelineState(gpu.seedPSO)
                    enc.setTexture(img, index: 0)
                    enc.setTexture(b.write, index: 1)
                    enc.setBytes(&su, length: MemoryLayout<SimUniforms>.stride, index: 0)
                    enc.dispatchThreadgroups(groups(inc), threadsPerThreadgroup: MTLSize(width: 16, height: 16, depth: 1))
                    b.cur = 1 - b.cur
                } else {
                    su.reseed = 1
                    dispatchStep(enc, b, &su, c)
                }
                c.ackSeed()
            } else {
                step(enc, b, inc, c, incoming: true)
            }
        }
        enc.endEncoding()
    }

    private func groups(_ s: Slot) -> MTLSize { MTLSize(width: (s.simW + 15) / 16, height: (s.simH + 15) / 16, depth: 1) }

    private func dispatchStep(_ enc: MTLComputeCommandEncoder, _ g: SimGrid, _ su: inout SimUniforms, _ c: Conductor) {
        var spec = c.spectrum
        enc.setComputePipelineState(gpu.simPSO)
        enc.setTexture(g.read, index: 0)
        enc.setTexture(g.write, index: 1)
        enc.setBytes(&su, length: MemoryLayout<SimUniforms>.stride, index: 0)
        enc.setBytes(&spec, length: spec.count * MemoryLayout<Float>.stride, index: 1)
        enc.setBytes(&zeroSplats, length: zeroSplats.count * MemoryLayout<SIMD4<Float>>.stride, index: 2)
        enc.dispatchThreadgroups(MTLSize(width: (Int(su.w) + 15) / 16, height: (Int(su.h) + 15) / 16, depth: 1),
                                 threadsPerThreadgroup: MTLSize(width: 16, height: 16, depth: 1))
        g.cur = 1 - g.cur
    }

    private func step(_ enc: MTLComputeCommandEncoder, _ g: SimGrid, _ slot: Slot, _ c: Conductor, incoming: Bool) {
        let fresh = g.ensure(gpu.device, slot.simW, slot.simH)
        let reseed = slot.reseed || fresh
        let n = reseed ? 1 : slot.steps
        guard n > 0 else { c.consume(incoming: incoming, steps: 0); return }
        var spec = c.spectrum
        var splats = zeroSplats
        for (i, s) in slot.splats.prefix(8).enumerated() { splats[i] = s }
        var su = c.simUniforms(slot)
        enc.setComputePipelineState(gpu.simPSO)
        for i in 0..<n {
            su.reseed = (reseed && i == 0) ? 1 : 0
            su.frame = slot.simFrame &+ Int32(i)
            su.nSplat = i == 0 ? Int32(min(slot.splats.count, 8)) : 0
            su.emit = (i == 0 && slot.scene.emit) ? 1 : 0
            enc.setTexture(g.read, index: 0)
            enc.setTexture(g.write, index: 1)
            enc.setBytes(&su, length: MemoryLayout<SimUniforms>.stride, index: 0)
            enc.setBytes(&spec, length: spec.count * MemoryLayout<Float>.stride, index: 1)
            enc.setBytes(&splats, length: splats.count * MemoryLayout<SIMD4<Float>>.stride, index: 2)
            enc.dispatchThreadgroups(groups(slot), threadsPerThreadgroup: MTLSize(width: 16, height: 16, depth: 1))
            g.cur = 1 - g.cur
        }
        c.consume(incoming: incoming, steps: n)
    }
}

// MARK: - Renderer (one per screen; owns its compose/trail buffers)

final class Renderer: NSObject, MTKViewDelegate {
    let gpu: GPU
    let conductor: Conductor
    let world: World
    let mirror: Bool
    private var compA: MTLTexture?
    private var compB: MTLTexture?
    private(set) var frames = 0

    init(gpu: GPU, conductor: Conductor, world: World, mirror: Bool) {
        self.gpu = gpu; self.conductor = conductor; self.world = world; self.mirror = mirror
    }

    private func ensureCompose(_ w: Int, _ h: Int, _ cmd: MTLCommandBuffer) {
        if let a = compA, a.width == w, a.height == h { return }
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: w, height: h, mipmapped: false)
        d.usage = [.renderTarget, .shaderRead]
        d.storageMode = .private
        compA = gpu.device.makeTexture(descriptor: d)
        compB = gpu.device.makeTexture(descriptor: d)
        for t in [compA!, compB!] {
            let rp = MTLRenderPassDescriptor()
            rp.colorAttachments[0].texture = t
            rp.colorAttachments[0].loadAction = .clear
            rp.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
            rp.colorAttachments[0].storeAction = .store
            cmd.makeRenderCommandEncoder(descriptor: rp)?.endEncoding()
        }
    }

    func encode(_ cmd: MTLCommandBuffer, target: MTLTexture) {
        world.advance(cmd, conductor, seedImage: compA)
        ensureCompose(target.width, target.height, cmd)
        guard let simA = world.a.texture, let a = compA, let b = compB else { return }
        let simB = (conductor.inc != nil ? world.b.texture : nil) ?? simA
        var u = conductor.u
        u.resX = Float(target.width); u.resY = Float(target.height); u.screenMirror = mirror ? 1 : 0
        var pA = conductor.sceneParams(conductor.cur)
        var pB = conductor.inc.map { conductor.sceneParams($0) } ?? pA

        func pass(_ target: MTLTexture, _ pso: MTLRenderPipelineState, _ textures: [MTLTexture]) {
            let rp = MTLRenderPassDescriptor()
            rp.colorAttachments[0].texture = target
            rp.colorAttachments[0].loadAction = .dontCare
            rp.colorAttachments[0].storeAction = .store
            guard let e = cmd.makeRenderCommandEncoder(descriptor: rp) else { return }
            e.setRenderPipelineState(pso)
            e.setFragmentBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 0)
            e.setFragmentBytes(&pA, length: MemoryLayout<SceneParams>.stride, index: 1)
            e.setFragmentBytes(&pB, length: MemoryLayout<SceneParams>.stride, index: 2)
            for (i, t) in textures.enumerated() { e.setFragmentTexture(t, index: i) }
            e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            e.endEncoding()
        }
        pass(b, gpu.composePSO, [simA, simB, a])
        pass(target, gpu.postPSO, [b])
        swap(&compA, &compB)
    }

    func draw(in view: MTKView) {
        conductor.update(now: CACurrentMediaTime())
        guard let drawable = view.currentDrawable, let cmd = gpu.queue.makeCommandBuffer() else { return }
        encode(cmd, target: drawable.texture)
        frames += 1
        cmd.present(drawable)
        cmd.commit()
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}
}

// MARK: - Offscreen test modes (no window, no permissions)

private func offscreenTarget(_ gpu: GPU, _ w: Int, _ h: Int) -> MTLTexture {
    let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: w, height: h, mipmapped: false)
    d.usage = [.renderTarget]
    d.storageMode = .managed
    return gpu.device.makeTexture(descriptor: d)!
}

/// Renders `frames` frames of demo audio; calls `shot(i)` to decide which frames to capture.
private func drive(_ gpu: GPU, _ c: Conductor, _ r: Renderer, _ target: MTLTexture, from: Int, frames: Int,
                   silent: Bool, synth: DemoSynth, capture: (Int) -> Bool, got: (Int, CGImage) -> Void,
                   gpuMs: inout [Double]) {
    let lock = NSLock()
    var ms: [Double] = []
    for i in from..<(from + frames) {
        if !silent {
            let s = synth.render(800)
            s.withUnsafeBufferPointer { c.ring.push($0.baseAddress!, count: s.count, sampleRate: synth.sr) }
        }
        c.update(now: Double(i) / 60)
        let cmd = gpu.queue.makeCommandBuffer()!
        r.encode(cmd, target: target)
        let shot = capture(i)
        if shot {
            let blit = cmd.makeBlitCommandEncoder()!
            blit.synchronize(resource: target)
            blit.endEncoding()
        }
        cmd.addCompletedHandler { cb in lock.lock(); ms.append((cb.gpuEndTime - cb.gpuStartTime) * 1000); lock.unlock() }
        cmd.commit()
        cmd.waitUntilCompleted()
        if shot, let img = captureImage(target) { got(i, img) }
    }
    gpuMs += ms
}

func runSnapshot(dir: String, width: Int, height: Int, preferDiscrete: Bool, silent: Bool = false) -> Int32 {
    do {
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let gpu = try GPU(preferDiscrete: preferDiscrete)
        print("device: \(gpu.device.name)  size: \(width)x\(height)")
        let target = offscreenTarget(gpu, width, height)
        let configs: [(Kind, String, Int, Float)] = [
            (.cyclic, "Cyclic Spirals", 0, 1), (.cyclic, "Demons", 1, 8),
            (.generations, "Brian's Brain", 0, 1), (.generations, "Belzhab", 1, 6),
            (.generations, "Life", 1, 8), (.grayScott, "Coral", 0, 1),
            (.grayScott, "Mitosis", 1, 6), (.elementary, "Rule 90", 2, 2),
            (.elementary, "Rule 30", 0, 1),
        ]
        var images: [CGImage] = []
        var all: [Double] = []
        for (ci, cfg) in configs.enumerated() {
            let c = Conductor()
            c.autoDirect = false
            c.reset(now: 0, aspect: Float(width) / Float(height))
            var sc = SceneState(preset: Catalog.find(cfg.0, cfg.1))
            sc.mapping = cfg.2; sc.mirrors = cfg.3; sc.palette = ci % 7; sc.emit = true
            c.force(sc, now: 0)
            let r = Renderer(gpu: gpu, conductor: c, world: World(gpu: gpu), mirror: false)
            var ms: [Double] = []
            drive(gpu, c, r, target, from: 0, frames: 480, silent: silent, synth: DemoSynth(),
                  capture: { $0 == 479 }, got: { _, img in images.append(img) }, gpuMs: &ms)
            let s = ms.dropFirst(30).sorted()
            all += s
            print(String(format: "%-16@ median %.2f ms  p95 %.2f ms", cfg.1 as NSString,
                         s[s.count / 2], s[Int(Double(s.count) * 0.95)]))
        }
        writeContactSheet(images, cols: 3, tileW: width / 2, tileH: height / 2, path: "\(dir)/contact.png")
        all.sort()
        print(String(format: "overall GPU ms/frame: median %.2f  p95 %.2f", all[all.count / 2], all[Int(Double(all.count) * 0.95)]))
        return 0
    } catch {
        print("snapshot failed: \(error)")
        return 1
    }
}

/// Every transition effect, captured mid-morph between two different automata.
func runTransitionGallery(dir: String, width: Int, height: Int) -> Int32 {
    do {
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let gpu = try GPU(preferDiscrete: false)
        let target = offscreenTarget(gpu, width, height)
        let pairs: [((Kind, String, Int), (Kind, String, Int))] = [
            ((.grayScott, "Coral", 0), (.cyclic, "Cyclic Spirals", 1)),
            ((.cyclic, "Turbulent Phase", 1), (.generations, "Life", 0)),
            ((.generations, "Star Wars", 1), (.grayScott, "Mitosis", 1)),
            ((.elementary, "Rule 90", 2), (.grayScott, "Labyrinth", 0)),
            ((.grayScott, "Worms", 1), (.generations, "Belzhab", 1)),
            ((.cyclic, "Perfect Spirals", 0), (.elementary, "Rule 30", 2)),
            ((.generations, "Day & Night", 0), (.cyclic, "Demons", 1)),
            ((.grayScott, "Holes", 0), (.generations, "Brian's Brain", 1)),
        ]
        var images: [CGImage] = []
        var ms: [Double] = []
        for (fx, pair) in pairs.enumerated() {
            let c = Conductor()
            c.autoDirect = false
            c.reset(now: 0, aspect: Float(width) / Float(height))
            var a = SceneState.make(Catalog.find(pair.0.0, pair.0.1)); a.mapping = pair.0.2; a.palette = fx % 7
            var b = SceneState.make(Catalog.find(pair.1.0, pair.1.1)); b.mapping = pair.1.2; b.palette = (fx + 3) % 7
            if a.preset.kind == .elementary { a.mapping = 2 }
            if b.preset.kind == .elementary { b.mapping = 2 }
            c.force(a, now: 0)
            let r = Renderer(gpu: gpu, conductor: c, world: World(gpu: gpu), mirror: false)
            let synth = DemoSynth()
            drive(gpu, c, r, target, from: 0, frames: 300, silent: false, synth: synth,
                  capture: { _ in false }, got: { _, _ in }, gpuMs: &ms)
            c.beginTransition(now: 300.0 / 60, to: b, effect: fx)
            // capture ~45% of the way through
            drive(gpu, c, r, target, from: 300, frames: 100, silent: false, synth: synth,
                  capture: { $0 == 300 + 99 }, got: { _, img in images.append(img) }, gpuMs: &ms)
            print("\(Catalog.effects[fx]): \(pair.0.1) -> \(pair.1.1)")
        }
        writeContactSheet(images, cols: 4, tileW: width / 2, tileH: height / 2, path: "\(dir)/transitions.png")
        ms.sort()
        print(String(format: "GPU ms/frame incl. transitions: median %.2f  p95 %.2f", ms[ms.count / 2], ms[Int(Double(ms.count) * 0.95)]))
        return 0
    } catch {
        print("gallery failed: \(error)")
        return 1
    }
}

/// Long offscreen session with the automatic director: exercises mutations, transitions and grid reallocation.
func runDirectorSoak(dir: String, width: Int, height: Int, seconds: Int) -> Int32 {
    do {
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let gpu = try GPU(preferDiscrete: false)
        let target = offscreenTarget(gpu, width, height)
        let c = Conductor()
        c.reset(now: 0, aspect: Float(width) / Float(height))
        let r = Renderer(gpu: gpu, conductor: c, world: World(gpu: gpu), mirror: false)
        var images: [CGImage] = []
        var ms: [Double] = []
        let every = 60 * seconds / 12
        drive(gpu, c, r, target, from: 0, frames: 60 * seconds, silent: false, synth: DemoSynth(),
              capture: { $0 % every == every - 1 }, got: { i, img in
                  images.append(img)
                  print(String(format: "t=%5.1fs  %@%@", Double(i) / 60, c.sceneName as NSString,
                               c.inc != nil ? " (morphing)" : ""))
              }, gpuMs: &ms)
        writeContactSheet(images, cols: 4, tileW: width / 3, tileH: height / 3, path: "\(dir)/director.png")
        ms.sort()
        print(String(format: "GPU ms/frame: median %.2f  p95 %.2f  max %.2f", ms[ms.count / 2], ms[Int(Double(ms.count) * 0.95)], ms.last!))
        return 0
    } catch {
        print("soak failed: \(error)")
        return 1
    }
}

private func captureImage(_ tex: MTLTexture) -> CGImage? {
    let w = tex.width, h = tex.height
    var bytes = [UInt8](repeating: 0, count: w * h * 4)
    tex.getBytes(&bytes, bytesPerRow: w * 4, from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0)
    let info = CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
    guard let provider = CGDataProvider(data: Data(bytes) as CFData) else { return nil }
    return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4,
                   space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: info, provider: provider,
                   decode: nil, shouldInterpolate: false, intent: .defaultIntent)
}

private func writePNG(_ img: CGImage, _ path: String) {
    guard let dest = CGImageDestinationCreateWithURL(URL(fileURLWithPath: path) as CFURL, "public.png" as CFString, 1, nil)
    else { return }
    CGImageDestinationAddImage(dest, img, nil)
    CGImageDestinationFinalize(dest)
}

private func writeContactSheet(_ imgs: [CGImage], cols: Int, tileW: Int, tileH: Int, path: String) {
    guard !imgs.isEmpty else { return }
    let rows = (imgs.count + cols - 1) / cols
    let gap = 6
    let W = cols * tileW + (cols + 1) * gap, H = rows * tileH + (rows + 1) * gap
    guard let ctx = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: 0,
                              space: CGColorSpace(name: CGColorSpace.sRGB)!,
                              bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return }
    ctx.setFillColor(CGColor(gray: 0.15, alpha: 1))
    ctx.fill(CGRect(x: 0, y: 0, width: W, height: H))
    ctx.interpolationQuality = .high
    for (i, img) in imgs.enumerated() {
        let c = i % cols, r = i / cols
        let x = gap + c * (tileW + gap), y = H - (gap + (r + 1) * tileH + r * gap)
        ctx.draw(img, in: CGRect(x: x, y: y, width: tileW, height: tileH))
    }
    if let out = ctx.makeImage() { writePNG(out, path) }
}
