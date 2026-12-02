import Foundation
import Metal
import MetalKit
import QuartzCore
import ImageIO
import simd

// Must match `struct U` in Shaders.metal (28 floats, no padding).
struct Uniforms {
    var time: Float = 0, dt: Float = 1.0 / 60, resX: Float = 1, resY: Float = 1
    var bass: Float = 0, mid: Float = 0, high: Float = 0, level: Float = 0
    var beat: Float = 0, sinceBeat: Float = 10, flash: Float = 0, hue: Float = 0
    var fade: Float = 0, mirror: Float = 0, present: Float = 0, mix: Float = 0
    var tension: Float = 0, release: Float = 0, calm: Float = 0, width: Float = 0   // song structure, stereo width
    var panB: Float = 0, panM: Float = 0, panH: Float = 0, minor: Float = 0          // stereo pan, minor key
    var melt: Float = 1, keyConf: Float = 0, pad0: Float = 0, pad1: Float = 0       // desktop melt progress
}

// Must match `struct SceneP` in Shaders.metal (36 floats, no padding).
struct SceneParams {
    var id: Float = 0, orient: Float = 0, texA: Float = 0, texB: Float = 0
    var texMix: Float = 0, plateA: Float = 0, plateB: Float = 0, plateMix: Float = 0
    var travel: Float = 0, speed: Float = 1, jewels: Float = 0, hueOff: Float = 0
    var zoom: Float = 1, decay: Float = 0.9, fbRot: Float = 0, turb: Float = 0
    var rise: Float = 0, curl: Float = 0, keep: Float = 1, gain: Float = 0
    var segments: Float = 8, rot: Float = 0, progress: Float = 0, cool: Float = 0
    var ca: Float = 0.004, bloomK: Float = 0.06, pad0: Float = 0, pad1: Float = 0
    var modAmt: Float = 0, modRot: Float = 0, modScale: Float = 0, modHue: Float = 0
    var colorama: Float = 0, posterize: Float = 0, diffMix: Float = 0, postAmt: Float = 0
}

// MARK: - GPU context (device + pipelines, shared by all screens)

final class GPU {
    let device: MTLDevice
    let queue: MTLCommandQueue
    let scenePSO: MTLRenderPipelineState
    let postPSO: MTLRenderPipelineState
    let blank: MTLTexture                        // stands in for the desktop when there isn't one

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
        func pso(_ frag: String, _ fmt: MTLPixelFormat) throws -> MTLRenderPipelineState {
            let d = MTLRenderPipelineDescriptor()
            d.vertexFunction = lib.makeFunction(name: "vmain")
            d.fragmentFunction = lib.makeFunction(name: frag)
            d.colorAttachments[0].pixelFormat = fmt
            return try dev.makeRenderPipelineState(descriptor: d)
        }
        scenePSO = try pso("fscene", .rgba16Float)
        postPSO = try pso("fpost", .bgra8Unorm)
        let bd = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: 1, height: 1, mipmapped: false)
        bd.usage = [.shaderRead]
        blank = dev.makeTexture(descriptor: bd)!
        var zero: UInt32 = 0
        blank.replace(region: MTLRegionMake2D(0, 0, 1, 1), mipmapLevel: 0, withBytes: &zero, bytesPerRow: 4)
    }
}

// MARK: - Chapters

enum ChapterKind: Int {
    case smoke = 0, corridor = 1, cosmos = 2, landscape = 3, alignment = 4, feedback = 5
    case trinity = 6, void = 7, phosphenes = 8, rail = 9
}

/// One stretch of the journey. Its pattern and colour plate evolve slowly while it plays.
struct Chapter {
    var kind: ChapterKind
    var name: String
    var duration: Double                      // seconds at normal pace (.infinity = until changed)
    var orient: Float = 0                     // Star Gate: 1 = vertical slit
    var jewels = false
    var start: Double = 0
    var progress: Float = 0
    var travel = Float.random(in: 0..<400)
    var hueOff = Float.random(in: 0..<1)
    var jewelLevel: Float = 0
    // slow pattern evolution (corridor artwork / terrain type) and colour plates
    var tex = 0, texNext = 0, texMix: Float = 0, texBlending = false, texTimer: Double = 0
    var plate = 0, plateNext = 0, plateMix: Float = 0, plateBlending = false, plateTimer: Double = 0
    // Smoke & Mirrors state (the original behaviour)
    var segIdx = Int.random(in: 0..<8)
    var dir: Float = Bool.random() ? 1 : -1
    var rot: Float = 0
    var beats = 0
    var lastSection: Double = 0
    var params = SceneParams()

    static func smoke(_ d: Double) -> Chapter { Chapter(kind: .smoke, name: "Smoke & Mirrors", duration: d) }
    static func corridor(vertical: Bool, _ d: Double, firstArt: Int? = nil) -> Chapter {
        var c = Chapter(kind: .corridor, name: vertical ? "Star Gate · vertical slit" : "Star Gate · horizontal slit", duration: d)
        c.orient = vertical ? 1 : 0
        c.tex = firstArt ?? Int.random(in: 0..<6)
        return c
    }
    static func cosmos(jewels: Bool, _ d: Double) -> Chapter {
        var c = Chapter(kind: .cosmos, name: jewels ? "Jewels" : "Cloud Tank", duration: d)
        c.jewels = jewels
        return c
    }
    static func landscape(_ d: Double) -> Chapter {
        var c = Chapter(kind: .landscape, name: "Landscapes", duration: d)
        c.tex = Int.random(in: 0..<3)
        return c
    }
    static func alignment(_ d: Double) -> Chapter { Chapter(kind: .alignment, name: "Alignment", duration: d) }
    static func trinity(_ d: Double) -> Chapter { Chapter(kind: .trinity, name: "Trinity", duration: d) }
    static func void(_ d: Double) -> Chapter { Chapter(kind: .void, name: "The Void", duration: d) }
    static func phosphenes(_ d: Double) -> Chapter {
        var c = Chapter(kind: .phosphenes, name: "Phosphenes", duration: d)
        c.tex = Int.random(in: 0..<6)
        return c
    }
    static func rail(_ d: Double) -> Chapter { Chapter(kind: .rail, name: "Rail", duration: d) }
    static func feedback(_ d: Double) -> Chapter {
        var c = Chapter(kind: .feedback, name: "Feedback", duration: d)
        c.tex = Int.random(in: 0..<4)
        return c
    }
}

// MARK: - Conductor: audio analysis + the director that paces the journey

final class Conductor {
    let ring = SampleRing()
    lazy var analyzer = Analyzer(ring: ring)
    lazy var harmony = Harmony(ring: ring)
    let structure = Structure()
    private(set) var u = Uniforms()
    /// [0..63] band levels, [64..127] per-band stereo pan (-1 left ... 1 right)
    private(set) var spectrum = [Float](repeating: 0, count: Analyzer.bandCount * 2)
    private(set) var bursts = [SIMD4<Float>](repeating: SIMD4(0, 0, 99, 0), count: 4)
    private(set) var cur = Chapter.smoke(.infinity)
    private(set) var inc: Chapter?

    var visual = "journey"                       // journey | smoke | stargate
    var pace: Double = 1                         // >1 lets every chapter play out longer
    var sectionBeats = 16                        // Smoke & Mirrors: beats between mirror-count changes
    var forced: Chapter?                         // testing: hold one chapter
    var followStructure = true                   // builds, drops and section boundaries steer the director
    var keyColour = true                         // the music's key and chords steer the palette
    var onChapterChange: ((String) -> Void)?
    var onEvent: ((String) -> Void)?             // listening log (tests)

    private let segOptions: [Float] = [8, 6, 12, 5, 10, 7, 16, 9]
    private var last: Double = -1, start: Double = 0, lastOnset: Double = -100
    private var transStart: Double = 0, transDur: Double = 10
    private var plan: [Chapter] = []
    private var planIdx = 0
    private var burstIdx = 0
    private var hueBase: Float = 0, hueSway: Float = 0, hueUser: Float = 0
    private var clock: Double = 0                // shader time: slows in breakdowns, quickens in builds

    var chapterName: String { cur.name }

    /// The order follows the film's: the alignment, the Star Gate, astronomical phenomena made in a
    /// cloud tank, more Star Gate, the jewels, colour-filtered landscapes. Then the original smoke
    /// (an iris of sorts) before the gate opens again.
    private func makePlan(first: Bool) -> [Chapter] {
        switch visual {
        case "smoke":
            return [.smoke(.infinity)]
        case "stargate":
            return [.corridor(vertical: true, 150, firstArt: 0), .corridor(vertical: false, 150)]
        case "part8": return [.trinity(180)]
        case "void": return [.void(170)]
        case "phosphenes": return [.phosphenes(180)]
        case "rail": return [.rail(160)]
        case "tour":
            // the 2001 journey, with the new worlds woven in where their moods fit
            var list: [Chapter] = first ? [.alignment(40)] : []
            list += [.corridor(vertical: true, 140, firstArt: first ? 0 : nil),
                     .cosmos(jewels: false, 100),
                     .trinity(150),
                     .corridor(vertical: false, 130),
                     .cosmos(jewels: true, 90),
                     .void(140),
                     .feedback(110),
                     .phosphenes(140),
                     .landscape(140),
                     .rail(130),
                     .smoke(120)]
            return list
        default:
            var list: [Chapter] = first ? [.alignment(40)] : []
            list += [.corridor(vertical: true, 150, firstArt: first ? 0 : nil),
                     .cosmos(jewels: false, 100),
                     .corridor(vertical: false, 140),
                     .cosmos(jewels: true, 100),
                     .feedback(120),
                     .landscape(160),
                     .smoke(120)]
            return list
        }
    }

    private func nextChapter() -> Chapter {
        planIdx += 1
        if planIdx >= plan.count { plan = makePlan(first: false); planIdx = 0 }
        return plan[planIdx]
    }

    private func announce(_ name: String) {
        NSLog("SmokeMirrors: chapter %@", name)
        onChapterChange?(name)
    }

    func reset(now: Double, melt: Bool = false) {
        start = now; last = -1; lastOnset = -100
        u = Uniforms()
        hueBase = Float.random(in: 0..<1); hueSway = 0; hueUser = 0
        u.hue = hueBase
        u.melt = melt ? 0 : 1
        clock = 0
        for i in spectrum.indices { spectrum[i] = 0 }
        for i in bursts.indices { bursts[i] = SIMD4(0, 0, 99, 0) }
        analyzer.reset()
        harmony.reset()
        structure.reset()
        harmony.onChange = { [weak self] msg in self?.onEvent?(msg) }
        if visual == "alternate" { visual = "journey" }
        if let f = forced {
            cur = f
        } else {
            plan = makePlan(first: true)
            planIdx = 0
            cur = plan[0]
        }
        cur.start = now; cur.texTimer = now; cur.plateTimer = now; cur.lastSection = now
        inc = nil
        announce(cur.name)
    }

    /// The usual crossfade: 10 s (longer when unhurried), stretched to ~16 s in a breakdown.
    private var normalFade: Double { 10 * max(1, pace) * (1 + 0.6 * Double(u.calm)) }

    private func beginTransition(_ now: Double, to next: Chapter, fade: Double? = nil) {
        guard inc == nil else { return }
        var c = next
        c.start = now; c.texTimer = now; c.plateTimer = now; c.lastSection = now
        inc = c
        transStart = now
        transDur = fade ?? normalFade
        announce(c.name)
    }

    // MARK: Trip Mode controls

    private var nowish: Double { max(last, start) }
    func skip() {
        if visual == "smoke" { nextSection(&cur, nowish) } else { beginTransition(nowish, to: nextChapter()) }
    }
    func toggleScene() {
        if cur.kind == .smoke { if visual != "smoke" { beginTransition(nowish, to: nextChapter()) } }
        else { beginTransition(nowish, to: .smoke(120)) }
    }
    func nextPattern() {
        switch cur.kind {
        case .smoke: nextSection(&cur, nowish)
        case .cosmos: cur.jewels.toggle(); if !cur.jewels { cur.jewelLevel = 0 }
        case .corridor, .landscape, .feedback, .phosphenes: cur.texTimer = -1e9; cur.plateTimer = -1e9
        case .trinity, .void: cur.start -= cur.duration.isFinite ? cur.duration * pace * 0.2 : 0   // next stage
        case .rail: cur.hueOff += 0.3
        case .alignment: break
        }
    }
    func setHue(_ h: Float) { hueBase = h; u.hue = h }
    func shiftHue() { hueBase += 0.33; hueUser += 0.33; u.flash = 0.6 }

    private func nextSection(_ c: inout Chapter, _ now: Double) {
        c.segIdx = (c.segIdx + 1) % segOptions.count
        c.dir = -c.dir
        u.flash = 1
        c.lastSection = now
    }

    // MARK: per frame

    /// Idempotent within a frame, so several screens can call it.
    func update(now: Double) {
        if last >= 0 && now - last < 0.004 { return }
        let dt = last < 0 ? 1.0 / 60 : min(max(now - last, 1.0 / 240), 0.1)
        last = now
        let f = analyzer.analyze(dt: dt, now: now)
        harmony.update(now: now)
        let event = structure.update(f, dbs: analyzer.dbs, centers: analyzer.centers, chroma: harmony.chroma,
                                     dt: dt, now: now)
        let fdt = Float(dt)
        func follow(_ cur: Float, _ target: Float, _ up: Float, _ down: Float) -> Float {
            cur + (target - cur) * (1 - exp(-(target > cur ? up : down) * fdt))
        }
        u.bass = follow(u.bass, f.bass, 30, 5)
        u.mid = follow(u.mid, f.mid, 20, 4)
        u.high = follow(u.high, f.high, 30, 6)
        u.level = follow(u.level, f.level, 10, 2)
        u.present = follow(u.present, f.present ? 1 : 0, 2, 0.3)
        let bands = analyzer.bands, pans = analyzer.pans
        let nb = Analyzer.bandCount
        for i in 0..<nb {
            spectrum[i] = follow(spectrum[i], bands[i], 35, 7)
            spectrum[nb + i] = follow(spectrum[nb + i], pans[i], 10, 10)
        }
        // stereo image
        u.panB = follow(u.panB, f.panB, 4, 4)
        u.panM = follow(u.panM, f.panM, 4, 4)
        u.panH = follow(u.panH, f.panH, 4, 4)
        u.width = follow(u.width, f.width, 3, 1)
        // song structure
        u.tension = followStructure ? follow(u.tension, structure.tension, 3, 1.5) : 0
        u.calm = followStructure ? follow(u.calm, structure.calm, 1, 1) : 0
        u.release *= exp(-fdt / 1.2)

        if f.onset {
            u.beat = 1; u.sinceBeat = 0; lastOnset = now
            onBeat(&cur, now)
            if inc != nil { onBeat(&inc!, now) }
            if cur.kind == .cosmos || inc?.kind == .cosmos {         // a fresh bloom of ink
                bursts[burstIdx] = SIMD4(Float.random(in: -0.65...0.65), Float.random(in: -0.38...0.38), 0,
                                         u.hue + Float.random(in: 0..<1))
                burstIdx = (burstIdx + 1) % bursts.count
            }
        }
        for i in bursts.indices { bursts[i].z += fdt }
        u.beat *= exp(-fdt * 4.5)
        u.sinceBeat += fdt
        u.flash *= exp(-fdt * 2.5)

        if let event { onStructure(event, now) }

        // director: let each chapter play out, then land the change on a kick (or just go in silence).
        // Following the song, changes prefer drops and section boundaries (onStructure), so the timer
        // is only the fallback, and it waits for a build to finish.
        if forced == nil && inc == nil && cur.duration.isFinite {
            let elapsed = now - cur.start, due = cur.duration * pace
            let dueAt = followStructure ? due * 1.25 : due
            let building = followStructure && structure.tension > 0.35 && elapsed < due * 1.7
            if elapsed >= dueAt && !building && (f.onset || now - lastOnset > 3 || elapsed >= dueAt + 4) {
                beginTransition(now, to: nextChapter())
            }
        }
        if let incoming = inc {
            let tp = min(1, (now - transStart) / transDur)
            if tp >= 1 { cur = incoming; inc = nil; u.mix = 0 } else { u.mix = Float(tp * tp * (3 - 2 * tp)) }
        } else {
            u.mix = 0
        }

        advance(&cur, now, fdt)
        if inc != nil { advance(&inc!, now, fdt) }

        // colour: drift freely, or (when the music has a clear key) settle on the key's colour and sway with the chords
        let free = fdt * (0.01 + 0.03 * u.mid)
        if keyColour {
            let w = min(0.85, harmony.keyConf)
            var d = harmony.keyHue + hueUser + 0.04 * sin(u.time * 0.05) - hueBase
            d -= d.rounded()
            hueBase += (1 - w) * free + w * d * (1 - exp(-fdt / 6))
            hueSway = follow(hueSway, w * harmony.chordSway, 0.8, 0.8)
            u.minor = follow(u.minor, harmony.minor ? w : 0, 0.5, 0.5)
            u.keyConf = harmony.keyConf
        } else {
            hueBase += free
            hueSway = follow(hueSway, 0, 0.8, 0.8)
            u.minor = follow(u.minor, 0, 0.5, 0.5)
            u.keyConf = 0
        }
        hueBase -= floor(hueBase)
        u.hue = hueBase + hueSway
        u.hue -= floor(u.hue)

        clock += dt * Double(1 - 0.3 * u.calm + 0.15 * u.tension)
        u.time = Float(clock)
        u.dt = fdt
        u.fade = min(1, Float((now - start) / 2.0))
        if u.melt < 1 && now - start > 0.5 { u.melt = min(1, u.melt + fdt / 9 * (1 + 1.5 * u.beat)) }
    }

    /// Builds, drops and section changes, as heard by `Structure`.
    private func onStructure(_ e: Structure.Event, _ now: Double) {
        let elapsed = now - cur.start, due = cur.duration * pace
        let free = forced == nil && inc == nil && cur.duration.isFinite
        switch e {
        case .drop(let strength):
            onEvent?(String(format: "drop %.2f", strength))
            guard followStructure else { return }
            u.release = max(u.release, strength)
            u.flash = max(u.flash, 0.35 * strength)
            onDrop(&cur, now)
            if inc != nil { onDrop(&inc!, now) }
            if free && elapsed >= due * 0.5 { beginTransition(now, to: nextChapter(), fade: 2.5) }
        case .boundary(let strength):
            onEvent?(String(format: "section boundary %.1fσ", strength))
            guard followStructure else { return }
            if free && elapsed >= due * 0.75 { beginTransition(now, to: nextChapter()) }
        case .newSong:
            onEvent?("new song")
            guard followStructure else { return }
            if free && elapsed >= due * 0.4 { beginTransition(now, to: nextChapter(), fade: 6) }
        }
    }

    /// The drop turns the mirrors (or the pattern) even when the chapter stays.
    private func onDrop(_ c: inout Chapter, _ now: Double) {
        switch c.kind {
        case .smoke: nextSection(&c, now)
        case .feedback, .void, .phosphenes: c.segIdx = (c.segIdx + 1) % segOptions.count; c.dir = -c.dir
        case .rail, .trinity: c.hueOff += 0.15
        default: break
        }
    }

    var paramsA: SceneParams { cur.params }
    var paramsB: SceneParams { inc?.params ?? cur.params }

    private func onBeat(_ c: inout Chapter, _ now: Double) {
        c.beats += 1
        switch c.kind {
        case .smoke: if c.beats % max(4, sectionBeats) == 0 { nextSection(&c, now) }
        case .feedback, .void, .phosphenes:
            if c.beats % 16 == 0 { c.segIdx = (c.segIdx + 1) % segOptions.count; c.dir = -c.dir }
        default: break
        }
    }

    /// Feedback-loop settings for each Feedback patch (blended while patches crossfade).
    private func feedbackPatch(_ patch: Int, _ c: Chapter, _ k60: Float) -> SceneParams {
        var p = SceneParams()
        p.keep = 1
        p.bloomK = 0.08
        p.ca = 0.003 + 0.01 * u.beat
        switch patch % 4 {
        case 0:     // Melt: stripes displaced by their own colour, slowly growing
            p.zoom = pow(0.997, k60); p.fbRot = c.dir * 0.002 * k60
            p.decay = 1; p.keep = 0.93; p.gain = 0.07          // blend, not add: can't run away
            p.modAmt = (0.010 + 0.012 * u.bass) * k60
            p.colorama = 0.003 * k60
        case 1:     // Tunnel: scale + rotate + diff recursion
            p.zoom = pow(0.975 - 0.02 * u.bass - 0.02 * u.beat, k60)
            p.fbRot = c.dir * (0.008 + 0.03 * u.mid) * k60
            p.decay = pow(0.96, k60); p.gain = 0.9
            p.diffMix = 0.65
            p.colorama = 0.008 * k60
        case 2:     // Chroma Flow: colour edges push themselves along
            p.zoom = 1; p.decay = 1; p.keep = 0.95; p.gain = 0.05
            p.modHue = (5.0 + 12.0 * u.bass) * k60
            p.modAmt = 0.003 * k60
            p.colorama = 0.002 * k60
        default:    // Bloom: brightness-driven zoom and swirl, posterised
            p.zoom = pow(0.995, k60); p.decay = 1; p.keep = 0.85; p.gain = 0.15
            p.modScale = 0.25 * k60; p.modRot = (0.4 + 0.6 * u.mid) * k60
            p.posterize = 6; p.postAmt = 1
        }
        return p
    }

    /// Slow evolution inside a chapter: blend to a new pattern / colour plate every so often.
    private func evolve(_ c: inout Chapter, _ now: Double, _ fdt: Float, texCount: Int, texPeriod: Double,
                        plates: [Int], platePeriod: Double) {
        if c.texBlending {
            c.texMix = min(1, c.texMix + fdt / 7)
            if c.texMix >= 1 { c.tex = c.texNext; c.texMix = 0; c.texBlending = false; c.texTimer = now }
        } else if now - c.texTimer > texPeriod * pace {
            c.texNext = (c.tex + 1 + Int.random(in: 0..<(texCount - 1))) % texCount
            c.texBlending = true
        }
        if c.plateBlending {
            c.plateMix = min(1, c.plateMix + fdt / 5)
            if c.plateMix >= 1 { c.plate = c.plateNext; c.plateMix = 0; c.plateBlending = false; c.plateTimer = now }
        } else if now - c.plateTimer > platePeriod * pace {
            var n = plates.randomElement()!
            while n == c.plate && Set(plates).count > 1 { n = plates.randomElement()! }
            c.plateNext = n
            c.plateBlending = true
        }
    }

    private func advance(_ c: inout Chapter, _ now: Double, _ fdt: Float) {
        let k60 = fdt * 60
        let elapsed = now - c.start
        c.progress = c.duration.isFinite ? Float(min(1, elapsed / (c.duration * pace))) : 0.5
        var p = SceneParams()
        p.id = Float(c.kind.rawValue)
        p.hueOff = c.hueOff
        p.progress = c.progress
        switch c.kind {
        case .smoke:                                     // exactly the original behaviour
            if now - lastOnset > 6 && now - c.lastSection > 22 { nextSection(&c, now) }
            c.rot += fdt * (0.05 + 0.4 * u.mid + 0.3 * u.beat) * c.dir
            p.hueOff = 0
            p.segments = segOptions[c.segIdx]
            p.rot = c.rot
            p.fbRot = c.dir * (0.0012 + 0.006 * u.mid + 0.012 * u.beat) * k60
            p.zoom = pow(0.995 - 0.010 * u.bass - 0.022 * u.beat, k60)
            p.decay = pow(0.94 + 0.03 * (1 - u.present), k60)
            p.turb = 0.002 + 0.005 * u.high + 0.004 * u.beat
            p.rise = 0.0005
            p.cool = 0.03
            p.keep = 1; p.gain = 0.18
            p.ca = 0.004 + 0.012 * u.beat + 0.004 * u.high
            p.bloomK = 0.06 + 0.05 * u.beat
        case .corridor:
            evolve(&c, now, fdt, texCount: 6, texPeriod: 32, plates: [0, 0, 1, 2, 4], platePeriod: 48)
            let accel = 0.7 + 0.6 * c.progress               // each pass through the gate speeds up
            c.travel += fdt * (0.8 + 3.2 * u.bass + 6.0 * u.beat) * accel
            p.orient = c.orient
            p.travel = c.travel
            p.zoom = pow(0.985 - 0.015 * u.bass - 0.03 * u.beat, k60)
            p.decay = pow(0.84, k60)
            p.keep = 0.6; p.gain = 0.45
            p.ca = 0.006 + 0.02 * u.beat + 0.006 * u.high
            p.bloomK = 0.08 + 0.06 * u.beat
        case .cosmos:
            if c.jewels { c.jewelLevel = min(1, c.jewelLevel + fdt / 12) }
            p.jewels = c.jewelLevel
            p.zoom = pow(0.9995 - 0.002 * u.beat, k60)
            p.decay = pow(0.988, k60)
            p.curl = (0.0012 + 0.002 * u.bass) * k60
            p.rise = 0.00025 * k60
            p.modAmt = 0.0015 * k60                  // ink nudged by its own colour
            p.colorama = 0.0006 * k60                // slowly drifting hues
            p.keep = 1; p.gain = 0.05
            p.ca = 0.003 + 0.008 * u.beat
            p.bloomK = 0.12
        case .landscape:
            evolve(&c, now, fdt, texCount: 3, texPeriod: 45, plates: [0, 1, 2, 3, 4], platePeriod: 24)
            c.travel += fdt * (1.2 + 2.5 * u.bass + 3.0 * u.beat)
            p.travel = c.travel
            p.zoom = pow(0.993, k60)
            p.decay = pow(0.75, k60)
            p.keep = 0.25; p.gain = 0.85
            p.ca = 0.003 + 0.01 * u.beat
            p.bloomK = 0.05
        case .feedback:
            evolve(&c, now, fdt, texCount: 4, texPeriod: 30, plates: [0], platePeriod: 1e9)
            c.rot += fdt * (0.05 + 0.3 * u.mid) * c.dir
            let a = feedbackPatch(c.tex, c, k60)
            var q = a
            if c.texBlending {
                let b = feedbackPatch(c.texNext, c, k60)
                let t = c.texMix * c.texMix * (3 - 2 * c.texMix)
                func l(_ x: Float, _ y: Float) -> Float { x + (y - x) * t }
                q.zoom = l(a.zoom, b.zoom); q.fbRot = l(a.fbRot, b.fbRot); q.decay = l(a.decay, b.decay)
                q.gain = l(a.gain, b.gain); q.modAmt = l(a.modAmt, b.modAmt); q.modRot = l(a.modRot, b.modRot)
                q.modScale = l(a.modScale, b.modScale); q.modHue = l(a.modHue, b.modHue)
                q.colorama = l(a.colorama, b.colorama); q.diffMix = l(a.diffMix, b.diffMix)
                q.posterize = max(a.posterize, b.posterize); q.postAmt = l(a.postAmt, b.postAmt)
            }
            p.zoom = q.zoom; p.fbRot = q.fbRot; p.decay = q.decay; p.keep = q.keep; p.gain = q.gain
            p.modAmt = q.modAmt; p.modRot = q.modRot; p.modScale = q.modScale; p.modHue = q.modHue
            p.colorama = q.colorama; p.posterize = q.posterize; p.postAmt = q.postAmt; p.diffMix = q.diffMix
            p.ca = q.ca; p.bloomK = q.bloomK
            p.segments = [6, 8, 5, 7, 3, 4][c.segIdx % 6]
            p.rot = c.rot
        case .trinity:                                   // pushing into the cloud: zoom-out feedback, log-polar travel
            c.travel += fdt * (0.35 + 1.2 * u.bass + 2.0 * u.beat)
            p.travel = c.travel
            p.zoom = pow(0.988 - 0.012 * u.bass, k60)
            p.decay = pow(0.88, k60)
            let dark = 1 - 0.85 * Float(max(0, min(1, (Double(c.progress) - 0.78) / 0.15)))   // trails fade before the orb
            p.keep = 0.5 * dark; p.gain = 0.38
            p.ca = 0.002 + 0.006 * u.beat
            p.bloomK = 0.1
        case .void:
            c.rot += fdt * (0.03 + 0.2 * u.mid) * c.dir
            c.travel += fdt * (0.2 + 0.6 * u.bass)
            p.rot = c.rot
            p.travel = c.travel
            p.segments = [0, 6, 8, 0, 5, 10, 0, 7][c.segIdx % 8]       // sometimes mirrored, sometimes free
            p.zoom = pow(1.0 - 0.004 * u.bass, k60)
            p.decay = pow(0.86, k60)
            p.keep = 0.5; p.gain = 0.7
            p.colorama = 0.0015 * k60
            p.ca = 0.004 + 0.012 * u.beat
            p.bloomK = 0.14
        case .phosphenes:
            evolve(&c, now, fdt, texCount: 6, texPeriod: 25, plates: [0], platePeriod: 1e9)
            c.travel += fdt * (0.25 + 0.8 * u.bass + 1.5 * u.beat)
            c.rot += fdt * (0.05 + 0.3 * u.mid) * c.dir
            p.travel = c.travel
            p.rot = c.rot
            p.segments = [12, 16, 8, 20, 10, 14, 24, 18][c.segIdx % 8]
            p.zoom = pow(0.999, k60)
            p.decay = pow(0.9, k60)
            p.keep = 0.75; p.gain = 0.35
            p.modHue = 2.0 * k60
            p.colorama = 0.0008 * k60
            p.ca = 0.003 + 0.008 * u.beat
            p.bloomK = 0.09
        case .rail:
            c.travel += fdt * (4.0 + 7.0 * u.bass + 9.0 * u.beat)
            p.travel = c.travel
            p.zoom = pow(0.99 - 0.01 * u.beat, k60)
            p.decay = pow(0.7, k60)
            p.keep = 0.35; p.gain = 0.8
            p.ca = 0.004 + 0.02 * u.beat
            p.bloomK = 0.1
        case .alignment:
            p.zoom = 1
            p.decay = pow(0.9, k60)
            p.keep = 0.5; p.gain = 0
            p.ca = 0.002
            p.bloomK = 0.1
        }
        func ease(_ x: Float) -> Float { x * x * (3 - 2 * x) }
        p.texA = Float(c.tex); p.texB = Float(c.texNext); p.texMix = c.texBlending ? ease(c.texMix) : 0
        p.plateA = Float(c.plate); p.plateB = Float(c.plateNext); p.plateMix = c.plateBlending ? ease(c.plateMix) : 0
        c.params = p
    }
}

// MARK: - Renderer (one per screen; owns its feedback buffers)

final class Renderer: NSObject, MTKViewDelegate {
    let gpu: GPU
    let conductor: Conductor
    let mirror: Bool
    /// This screen as it looked just before the show started (melts away over the first seconds; GPU memory only).
    var desktop: MTLTexture?
    private var texA: MTLTexture?
    private var texB: MTLTexture?
    private(set) var frames = 0

    init(gpu: GPU, conductor: Conductor, mirror: Bool) {
        self.gpu = gpu; self.conductor = conductor; self.mirror = mirror
    }

    private func ensureBuffers(_ w: Int, _ h: Int, _ cmd: MTLCommandBuffer) {
        if let a = texA, a.width == w, a.height == h { return }
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: w, height: h, mipmapped: false)
        d.usage = [.renderTarget, .shaderRead]
        d.storageMode = .private
        texA = gpu.device.makeTexture(descriptor: d)
        texB = gpu.device.makeTexture(descriptor: d)
        for t in [texA!, texB!] {
            let rp = MTLRenderPassDescriptor()
            rp.colorAttachments[0].texture = t
            rp.colorAttachments[0].loadAction = .clear
            rp.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
            rp.colorAttachments[0].storeAction = .store
            cmd.makeRenderCommandEncoder(descriptor: rp)?.endEncoding()
        }
    }

    func encode(_ cmd: MTLCommandBuffer, target: MTLTexture) {
        ensureBuffers(target.width, target.height, cmd)
        guard let a = texA, let b = texB else { return }
        var u = conductor.u
        u.resX = Float(target.width); u.resY = Float(target.height); u.mirror = mirror ? 1 : 0
        if u.melt >= 1 { desktop = nil }                 // done melting: let the image go
        if desktop == nil { u.melt = 1 }
        let desk = desktop ?? gpu.blank
        var spec = conductor.spectrum
        var pA = conductor.paramsA, pB = conductor.paramsB
        var bursts = conductor.bursts

        func pass(_ target: MTLTexture, _ pso: MTLRenderPipelineState, _ input: MTLTexture, withSpectrum: Bool) {
            let rp = MTLRenderPassDescriptor()
            rp.colorAttachments[0].texture = target
            rp.colorAttachments[0].loadAction = .dontCare
            rp.colorAttachments[0].storeAction = .store
            guard let e = cmd.makeRenderCommandEncoder(descriptor: rp) else { return }
            e.setRenderPipelineState(pso)
            e.setFragmentBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 0)
            if withSpectrum { e.setFragmentBytes(&spec, length: spec.count * MemoryLayout<Float>.stride, index: 1) }
            e.setFragmentBytes(&pA, length: MemoryLayout<SceneParams>.stride, index: 2)
            e.setFragmentBytes(&pB, length: MemoryLayout<SceneParams>.stride, index: 3)
            e.setFragmentBytes(&bursts, length: bursts.count * MemoryLayout<SIMD4<Float>>.stride, index: 4)
            e.setFragmentTexture(input, index: 0)
            e.setFragmentTexture(desk, index: 1)
            e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            e.endEncoding()
        }
        pass(b, gpu.scenePSO, a, withSpectrum: true)
        pass(target, gpu.postPSO, b, withSpectrum: false)
        swap(&texA, &texB)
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

// MARK: - Offscreen snapshot / benchmark (no window, no permissions)
//
//   --snapshot DIR [--silent] [--size WxH] [--discrete]
//   -visual tour|journey|smoke|...  -pace P  -seconds S  -shots N  -from S (first shot time)
//   -chapter 0..9 (hold one)  -orient 0|1  -jewels 1  -tex N  -plate N  -chapterSeconds S
//   -follow 0 (ignore song structure)  -keyColour 0 (free colour drift)  -mono 1 (fold the demo to mono)
//   -desktopTest 1 (open on a synthetic desktop and melt it)

func runSnapshot(dir: String, width: Int, height: Int, preferDiscrete: Bool, silent: Bool = false) -> Int32 {
    do {
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let gpu = try GPU(preferDiscrete: preferDiscrete)
        print("device: \(gpu.device.name)  size: \(width)x\(height)")
        let d = UserDefaults.standard
        let conductor = Conductor()
        conductor.visual = d.string(forKey: "visual") ?? "journey"
        if d.object(forKey: "follow") != nil { conductor.followStructure = d.bool(forKey: "follow") }
        if d.object(forKey: "keyColour") != nil { conductor.keyColour = d.bool(forKey: "keyColour") }
        var simTime = 0.0
        conductor.onEvent = { msg in
            let song = DemoSynth.describe(simTime)
            print(String(format: "  [%6.1fs] %@   (demo: %@, %@ %@)", simTime, msg, song.section,
                         Harmony.names[song.tonic], song.minor ? "minor" : "major"))
        }
        if d.object(forKey: "pace") != nil { conductor.pace = d.double(forKey: "pace") }
        if d.object(forKey: "chapter") != nil, let kind = ChapterKind(rawValue: d.integer(forKey: "chapter")) {
            var c: Chapter
            switch kind {
            case .smoke: c = .smoke(.infinity)
            case .corridor: c = .corridor(vertical: d.integer(forKey: "orient") == 1, .infinity)
            case .cosmos: c = .cosmos(jewels: d.bool(forKey: "jewels"), .infinity)
            case .landscape: c = .landscape(.infinity)
            case .alignment: c = .alignment(16)
            case .feedback: c = .feedback(.infinity)
            case .trinity: c = .trinity(Double(d.integer(forKey: "chapterSeconds") > 0 ? d.integer(forKey: "chapterSeconds") : 60))
            case .void: c = .void(Double(d.integer(forKey: "chapterSeconds") > 0 ? d.integer(forKey: "chapterSeconds") : 60))
            case .phosphenes: c = .phosphenes(.infinity)
            case .rail: c = .rail(.infinity)
            }
            if d.object(forKey: "tex") != nil { c.tex = d.integer(forKey: "tex") }
            if d.object(forKey: "plate") != nil { c.plate = d.integer(forKey: "plate") }
            if c.jewels { c.jewelLevel = 1 }
            c.travel = 100; c.hueOff = 0; c.segIdx = 0; c.dir = 1               // repeatable, for A/B comparisons
            conductor.forced = c
        }
        let seconds = d.integer(forKey: "seconds") > 0 ? d.integer(forKey: "seconds") : 16
        let shotCount = d.integer(forKey: "shots") > 0 ? d.integer(forKey: "shots") : 6
        conductor.onChapterChange = { name in
            print(String(format: "  [%6.1fs] >> chapter %@   (demo: %@)", simTime, name, DemoSynth.describe(simTime).section))
        }
        conductor.structure.debug = d.bool(forKey: "debugStructure")
        let melt = d.bool(forKey: "desktopTest")
        conductor.reset(now: 0, melt: melt)
        if d.object(forKey: "hue") != nil { conductor.setHue(Float(d.double(forKey: "hue"))) }
        let renderer = Renderer(gpu: gpu, conductor: conductor, mirror: false)
        if melt { renderer.desktop = syntheticDesktop(gpu.device, width: width, height: height) }
        let mono = d.bool(forKey: "mono")
        let synth = DemoSynth()
        let td = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
        td.usage = [.renderTarget]
        td.storageMode = .managed
        let target = gpu.device.makeTexture(descriptor: td)!
        let total = seconds * 60
        let firstShot = d.object(forKey: "from") != nil ? min(Int(d.double(forKey: "from") * 60), total - 1) : min(120, total - 1)
        var shots = Set<Int>()
        for k in 0..<shotCount { shots.insert(firstShot + (total - 1 - firstShot) * k / max(1, shotCount - 1)) }
        var gpuMs: [Double] = []
        let lock = NSLock()
        for i in 0..<total {
            simTime = Double(i) / 60
            if !silent {
                var s = synth.render(800)
                if mono { for k in 0..<s.l.count { let m = (s.l[k] + s.r[k]) * 0.5; s.l[k] = m; s.r[k] = m } }
                s.l.withUnsafeBufferPointer { l in
                    s.r.withUnsafeBufferPointer { r in
                        conductor.ring.push(left: l.baseAddress!, right: r.baseAddress!, count: s.l.count, sampleRate: synth.sr)
                    }
                }
            }
            conductor.update(now: Double(i) / 60)
            let cmd = gpu.queue.makeCommandBuffer()!
            renderer.encode(cmd, target: target)
            if shots.contains(i) {
                let blit = cmd.makeBlitCommandEncoder()!
                blit.synchronize(resource: target)
                blit.endEncoding()
            }
            cmd.addCompletedHandler { c in lock.lock(); gpuMs.append((c.gpuEndTime - c.gpuStartTime) * 1000); lock.unlock() }
            cmd.commit()
            cmd.waitUntilCompleted()
            if shots.contains(i) {
                let path = "\(dir)/frame_\(String(format: "%05d", i)).png"
                savePNG(target, path: path)
                let u = conductor.u
                print(String(format: "%@  t=%.1fs  %@ p=%.2f%@", path, Double(i) / 60, conductor.chapterName as NSString,
                             conductor.cur.progress,
                             conductor.inc.map { " -> \($0.name) (\(Int(conductor.u.mix * 100))%)" } ?? ""))
                print(String(format: "      %@ T=%.2f calm=%.2f rel=%.2f | key %@ %.2f chord %@ hue=%.2f | pan %.2f/%.2f/%.2f w=%.2f | melt %.2f",
                             conductor.structure.section.rawValue, u.tension, u.calm, u.release,
                             conductor.harmony.keyName, u.keyConf, conductor.harmony.chordName, u.hue,
                             u.panB, u.panM, u.panH, u.width, u.melt))
                if conductor.structure.debug { print("      " + conductor.structure.debugLine) }
            }
        }
        let steady = gpuMs.dropFirst(30).sorted()
        let med = steady[steady.count / 2], p95 = steady[Int(Double(steady.count) * 0.95)]
        print(String(format: "GPU ms/frame: median %.2f  p95 %.2f  max %.2f", med, p95, steady.last ?? 0))
        return 0
    } catch {
        print("snapshot failed: \(error)")
        return 1
    }
}

/// A stand-in desktop for tests (never a real screen capture): wallpaper, menu bar, a few windows, a dock.
private func syntheticDesktop(_ device: MTLDevice, width w: Int, height h: Int) -> MTLTexture? {
    guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                              space: CGColorSpace(name: CGColorSpace.sRGB)!,
                              bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
    else { return nil }
    let W = CGFloat(w), H = CGFloat(h)
    let grad = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB)!,
                          colors: [CGColor(red: 0.10, green: 0.18, blue: 0.45, alpha: 1),
                                   CGColor(red: 0.55, green: 0.25, blue: 0.55, alpha: 1),
                                   CGColor(red: 0.95, green: 0.55, blue: 0.35, alpha: 1)] as CFArray,
                          locations: [0, 0.6, 1])!
    ctx.drawLinearGradient(grad, start: CGPoint(x: 0, y: H), end: CGPoint(x: W, y: 0), options: [])
    ctx.setFillColor(CGColor(gray: 0.92, alpha: 0.9)); ctx.fill(CGRect(x: 0, y: H - H * 0.03, width: W, height: H * 0.03))
    let wins: [(CGFloat, CGFloat, CGFloat, CGFloat)] = [(0.06, 0.18, 0.46, 0.62), (0.40, 0.30, 0.50, 0.55), (0.62, 0.08, 0.32, 0.40)]
    for (x, y, ww, hh) in wins {
        let r = CGRect(x: x * W, y: y * H, width: ww * W, height: hh * H)
        ctx.setFillColor(CGColor(gray: 0.98, alpha: 1)); ctx.addPath(CGPath(roundedRect: r, cornerWidth: 10, cornerHeight: 10, transform: nil)); ctx.fillPath()
        ctx.setFillColor(CGColor(gray: 0.86, alpha: 1)); ctx.fill(CGRect(x: r.minX, y: r.maxY - 28, width: r.width, height: 28))
        for (k, c) in [(0, CGColor(red: 1, green: 0.37, blue: 0.34, alpha: 1)), (1, CGColor(red: 1, green: 0.74, blue: 0.18, alpha: 1)),
                       (2, CGColor(red: 0.16, green: 0.79, blue: 0.25, alpha: 1))] {
            ctx.setFillColor(c); ctx.fillEllipse(in: CGRect(x: r.minX + 12 + CGFloat(k) * 20, y: r.maxY - 20, width: 12, height: 12))
        }
        var ly = r.maxY - 50
        var k = 0
        while ly > r.minY + 16 {
            ctx.setFillColor(CGColor(gray: 0.35, alpha: 1))
            ctx.fill(CGRect(x: r.minX + 18, y: ly, width: (r.width - 36) * CGFloat([0.9, 0.7, 0.8, 0.45, 0.85][k % 5]), height: 7))
            ly -= 18; k += 1
        }
    }
    ctx.setFillColor(CGColor(gray: 1, alpha: 0.35))
    ctx.addPath(CGPath(roundedRect: CGRect(x: W * 0.3, y: 6, width: W * 0.4, height: H * 0.07), cornerWidth: 14, cornerHeight: 14, transform: nil)); ctx.fillPath()
    for k in 0..<9 {
        ctx.setFillColor(CGColor(red: CGFloat(k % 3) * 0.4 + 0.1, green: CGFloat(k % 4) * 0.25 + 0.2, blue: 0.9 - CGFloat(k) * 0.08, alpha: 1))
        ctx.fill(CGRect(x: W * 0.315 + CGFloat(k) * W * 0.042, y: 12, width: H * 0.05, height: H * 0.05))
    }
    guard let img = ctx.makeImage() else { return nil }
    return try? MTKTextureLoader(device: device).newTexture(cgImage: img, options: [
        .SRGB: false,
        .textureUsage: NSNumber(value: MTLTextureUsage.shaderRead.rawValue),
        .textureStorageMode: NSNumber(value: MTLStorageMode.private.rawValue),
    ])
}

private func savePNG(_ tex: MTLTexture, path: String) {
    let w = tex.width, h = tex.height
    var bytes = [UInt8](repeating: 0, count: w * h * 4)
    tex.getBytes(&bytes, bytesPerRow: w * 4, from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0)
    let info = CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
    guard let provider = CGDataProvider(data: Data(bytes) as CFData),
          let img = CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: info, provider: provider,
                            decode: nil, shouldInterpolate: false, intent: .defaultIntent),
          let dest = CGImageDestinationCreateWithURL(URL(fileURLWithPath: path) as CFURL, "public.png" as CFString, 1, nil)
    else { return }
    CGImageDestinationAddImage(dest, img, nil)
    CGImageDestinationFinalize(dest)
}
