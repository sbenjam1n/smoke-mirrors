import Foundation
import Metal
import MetalKit
import QuartzCore
import ImageIO

// Must match `struct U` in Shaders.metal (24 floats, no padding).
struct Uniforms {
    var time: Float = 0, dt: Float = 1.0 / 60, resX: Float = 1, resY: Float = 1
    var bass: Float = 0, mid: Float = 0, high: Float = 0, level: Float = 0
    var beat: Float = 0, sinceBeat: Float = 10, segments: Float = 8, rot: Float = 0
    var fbRot: Float = 0, zoom: Float = 0.995, decay: Float = 0.955, flash: Float = 0
    var hue: Float = 0, fade: Float = 0, mirror: Float = 0, present: Float = 0
    var sceneMix: Float = 0, travel: Float = 0, sgVariant: Float = 0, pad: Float = 0
}

// MARK: - GPU context (device + pipelines, shared by all screens)

final class GPU {
    let device: MTLDevice
    let queue: MTLCommandQueue
    let scenePSO: MTLRenderPipelineState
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
        func pso(_ frag: String, _ fmt: MTLPixelFormat) throws -> MTLRenderPipelineState {
            let d = MTLRenderPipelineDescriptor()
            d.vertexFunction = lib.makeFunction(name: "vmain")
            d.fragmentFunction = lib.makeFunction(name: frag)
            d.colorAttachments[0].pixelFormat = fmt
            return try dev.makeRenderPipelineState(descriptor: d)
        }
        scenePSO = try pso("fscene", .rgba16Float)
        postPSO = try pso("fpost", .bgra8Unorm)
    }
}

// MARK: - Conductor: audio -> smoothed, musical control signals (one per show)

final class Conductor {
    let ring = SampleRing()
    lazy var analyzer = Analyzer(ring: ring)
    private(set) var u = Uniforms()
    private(set) var spectrum = [Float](repeating: 0, count: Analyzer.bandCount)
    private var last: Double = -1
    private var start: Double = 0
    private var beatCount = 0
    private var segIdx = 0
    private let segOptions: [Float] = [8, 6, 12, 5, 10, 7, 16, 9]
    private var dir: Float = 1
    private var lastSection: Double = 0
    private var lastOnset: Double = -100
    var sectionBeats = 16                        // beats between mirror-count changes

    // Scenes: 0 = Smoke & Mirrors, 1 = Stargate. "alternate" swaps every `alternateBeats` with a crossfade.
    var visual = "alternate"                     // alternate | smoke | stargate
    var alternateBeats = 64
    var forcedVariant: Int?                      // testing: pin the Stargate variant
    private var mixTarget: Float = 0
    private var mixLinear: Float = 0
    private var beatsInScene = 0
    private var lastSwitch: Double = 0
    var sceneName: String { mixTarget > 0.5 ? "Stargate" : "Smoke & Mirrors" }

    func reset(now: Double) {
        start = now; last = -1; beatCount = 0; lastSection = now; lastOnset = -100
        u = Uniforms()
        switch visual {
        case "smoke": mixTarget = 0
        case "stargate": mixTarget = 1
        default: mixTarget = Bool.random() ? 1 : 0
        }
        mixLinear = mixTarget
        beatsInScene = 0; lastSwitch = now
        u.sgVariant = Float(forcedVariant ?? Int.random(in: 0..<4))
        u.travel = Float.random(in: 0..<100)
        segIdx = Int.random(in: 0..<segOptions.count)
        u.segments = segOptions[segIdx]
        u.hue = Float.random(in: 0..<1)
        dir = Bool.random() ? 1 : -1
        for i in spectrum.indices { spectrum[i] = 0 }
        analyzer.reset()
    }

    /// Trip Mode controls.
    func skip() { nextSection(last >= 0 ? last : 0) }
    func shiftHue() { u.hue = (u.hue + 0.33).truncatingRemainder(dividingBy: 1); u.flash = 0.6 }
    func toggleScene() { switchScene(last >= 0 ? last : 0) }

    private func switchScene(_ now: Double) {
        mixTarget = 1 - mixTarget
        beatsInScene = 0
        lastSwitch = now
    }

    private func nextSection(_ now: Double) {
        segIdx = (segIdx + 1) % segOptions.count
        u.segments = segOptions[segIdx]
        var v = Float(Int.random(in: 0..<4))          // Stargate: new slit orientation / texture
        while v == u.sgVariant { v = Float(Int.random(in: 0..<4)) }
        if u.sceneMix > 0.5 && forcedVariant == nil { u.sgVariant = v }
        dir = -dir
        u.flash = 1
        lastSection = now
    }

    /// Idempotent within a frame, so several screens can call it.
    func update(now: Double) {
        if last >= 0 && now - last < 0.004 { return }
        let dt = last < 0 ? 1.0 / 60 : min(max(now - last, 1.0 / 240), 0.1)
        last = now
        let f = analyzer.analyze(dt: dt, now: now)
        let fdt = Float(dt)
        func follow(_ cur: Float, _ target: Float, _ up: Float, _ down: Float) -> Float {
            cur + (target - cur) * (1 - exp(-(target > cur ? up : down) * fdt))
        }
        u.bass = follow(u.bass, f.bass, 30, 5)
        u.mid = follow(u.mid, f.mid, 20, 4)
        u.high = follow(u.high, f.high, 30, 6)
        u.level = follow(u.level, f.level, 10, 2)
        u.present = follow(u.present, f.present ? 1 : 0, 2, 0.3)
        let bands = analyzer.bands
        for i in spectrum.indices { spectrum[i] = follow(spectrum[i], bands[i], 35, 7) }

        if f.onset {
            u.beat = 1; u.sinceBeat = 0; beatCount += 1; lastOnset = now
            if beatCount % max(4, sectionBeats) == 0 { nextSection(now) }
            beatsInScene += 1
            if visual == "alternate" && beatsInScene >= max(8, alternateBeats) { switchScene(now) }
        }
        if visual == "alternate" && now - lastOnset > 6 && now - lastSwitch > 90 { switchScene(now) }
        // crossfade between scenes over ~4 s
        let step = fdt / 4
        mixLinear = mixTarget > mixLinear ? min(mixTarget, mixLinear + step) : max(mixTarget, mixLinear - step)
        u.sceneMix = mixLinear * mixLinear * (3 - 2 * mixLinear)
        let m = u.sceneMix
        u.beat *= exp(-fdt * 4.5)
        u.sinceBeat += fdt
        u.flash *= exp(-fdt * 2.5)
        if now - lastOnset > 6 && now - lastSection > 22 { nextSection(now) }

        let k60 = fdt * 60
        u.rot += fdt * (0.05 + 0.4 * u.mid + 0.3 * u.beat) * dir
        // feedback: smoke swirls gently; the stargate streaks hard outward (rushing toward you)
        u.fbRot = (1 - m) * dir * (0.0012 + 0.006 * u.mid + 0.012 * u.beat) * k60
        let zoomA = 0.995 - 0.010 * u.bass - 0.022 * u.beat
        let zoomB = 0.985 - 0.015 * u.bass - 0.03 * u.beat
        u.zoom = pow(zoomA + (zoomB - zoomA) * m, k60)
        let decayA = 0.94 + 0.03 * (1 - u.present), decayB: Float = 0.84
        u.decay = pow(decayA + (decayB - decayA) * m, k60)
        // corridor speed: a slow drift in silence, a rush with the bass, a lunge on every kick
        u.travel += fdt * (0.8 + 3.2 * u.bass + 6.0 * u.beat)
        if u.travel > 10000 { u.travel -= 10000 }
        u.hue = (u.hue + fdt * (0.01 + 0.03 * u.mid)).truncatingRemainder(dividingBy: 1)
        u.time = Float(now - start)
        u.dt = fdt
        u.fade = min(1, Float((now - start) / 2.0))
    }
}

// MARK: - Renderer (one per screen; owns its feedback buffers)

final class Renderer: NSObject, MTKViewDelegate {
    let gpu: GPU
    let conductor: Conductor
    let mirror: Bool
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
        var spec = conductor.spectrum

        let rp1 = MTLRenderPassDescriptor()
        rp1.colorAttachments[0].texture = b
        rp1.colorAttachments[0].loadAction = .dontCare
        rp1.colorAttachments[0].storeAction = .store
        if let e = cmd.makeRenderCommandEncoder(descriptor: rp1) {
            e.setRenderPipelineState(gpu.scenePSO)
            e.setFragmentBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 0)
            e.setFragmentBytes(&spec, length: spec.count * MemoryLayout<Float>.stride, index: 1)
            e.setFragmentTexture(a, index: 0)
            e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            e.endEncoding()
        }
        let rp2 = MTLRenderPassDescriptor()
        rp2.colorAttachments[0].texture = target
        rp2.colorAttachments[0].loadAction = .dontCare
        rp2.colorAttachments[0].storeAction = .store
        if let e = cmd.makeRenderCommandEncoder(descriptor: rp2) {
            e.setRenderPipelineState(gpu.postPSO)
            e.setFragmentBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 0)
            e.setFragmentTexture(b, index: 0)
            e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            e.endEncoding()
        }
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

func runSnapshot(dir: String, width: Int, height: Int, preferDiscrete: Bool, silent: Bool = false) -> Int32 {
    do {
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let gpu = try GPU(preferDiscrete: preferDiscrete)
        print("device: \(gpu.device.name)  size: \(width)x\(height)")
        let conductor = Conductor()
        // honour -visual / -alternateBeats from the command line (UserDefaults argument domain)
        conductor.visual = UserDefaults.standard.string(forKey: "visual") ?? "alternate"
        let alt = UserDefaults.standard.integer(forKey: "alternateBeats")
        if alt > 0 { conductor.alternateBeats = alt }
        if UserDefaults.standard.object(forKey: "sgVariant") != nil {
            conductor.forcedVariant = UserDefaults.standard.integer(forKey: "sgVariant")
        }
        conductor.reset(now: 0)
        let renderer = Renderer(gpu: gpu, conductor: conductor, mirror: false)
        let synth = DemoSynth()
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
        d.usage = [.renderTarget]
        d.storageMode = .managed
        let target = gpu.device.makeTexture(descriptor: d)!
        let fps = 60.0
        let shots: Set<Int> = [150, 330, 520, 700, 905]
        var gpuMs: [Double] = []
        let lock = NSLock()
        for i in 0..<930 {
            if !silent {
                let s = synth.render(800)
                s.withUnsafeBufferPointer { conductor.ring.push($0.baseAddress!, count: s.count, sampleRate: synth.sr) }
            }
            conductor.update(now: Double(i) / fps)
            let cmd = gpu.queue.makeCommandBuffer()!
            renderer.encode(cmd, target: target)
            if shots.contains(i) {
                let blit = cmd.makeBlitCommandEncoder()!
                blit.synchronize(resource: target)
                blit.endEncoding()
            }
            cmd.addCompletedHandler { c in
                lock.lock(); gpuMs.append((c.gpuEndTime - c.gpuStartTime) * 1000); lock.unlock()
            }
            cmd.commit()
            cmd.waitUntilCompleted()
            if shots.contains(i) {
                let path = "\(dir)/frame_\(String(format: "%04d", i)).png"
                savePNG(target, path: path)
                let u = conductor.u
                print(String(format: "%@  t=%.1fs bass=%.2f mid=%.2f high=%.2f beat=%.2f segs=%.0f",
                             path, Double(i) / fps, u.bass, u.mid, u.high, u.beat, u.segments))
            }
        }
        let steady = gpuMs.dropFirst(30).sorted()
        let med = steady[steady.count / 2], p95 = steady[Int(Double(steady.count) * 0.95)]
        print(String(format: "GPU ms/frame: median %.2f  p95 %.2f  (%.0f fps headroom at median)", med, p95, 1000 / med))
        return 0
    } catch {
        print("snapshot failed: \(error)")
        return 1
    }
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
