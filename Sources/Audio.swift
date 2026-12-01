import Foundation
import Accelerate
import AVFoundation
import CoreMedia
import QuartzCore
import ScreenCaptureKit

// MARK: - Sample ring (mono, thread-safe)

final class SampleRing {
    private var buf: [Float]
    private var w = 0
    private let lock = NSLock()
    private var sr: Double = 48000
    private var lastPush: Double = 0

    init(capacity: Int = 1 << 14) { buf = [Float](repeating: 0, count: capacity) }

    func push(_ src: UnsafePointer<Float>, count: Int, sampleRate: Double) {
        lock.lock(); defer { lock.unlock() }
        sr = sampleRate
        lastPush = CACurrentMediaTime()
        let cap = buf.count
        var n = count, p = src
        if n > cap { p += n - cap; n = cap }
        let first = min(n, cap - w)
        buf.withUnsafeMutableBufferPointer { b in
            (b.baseAddress! + w).update(from: p, count: first)
            if n > first { b.baseAddress!.update(from: p + first, count: n - first) }
        }
        w = (w + n) % cap
    }

    /// Copies the newest `out.count` samples. Returns (sampleRate, isFresh).
    func latest(into out: inout [Float]) -> (Double, Bool) {
        lock.lock(); defer { lock.unlock() }
        let cap = buf.count, n = out.count
        let start = (w - n + cap) % cap
        let first = min(n, cap - start)
        buf.withUnsafeBufferPointer { b in
            out.withUnsafeMutableBufferPointer { o in
                o.baseAddress!.update(from: b.baseAddress! + start, count: first)
                if n > first { (o.baseAddress! + first).update(from: b.baseAddress!, count: n - first) }
            }
        }
        return (sr, CACurrentMediaTime() - lastPush < 0.3)
    }

    func clear() {
        lock.lock(); defer { lock.unlock() }
        for i in buf.indices { buf[i] = 0 }
        lastPush = 0
    }
}

// MARK: - Analyzer (FFT -> 64 log bands, bass/mid/high, onsets)

struct AudioFrame {
    var bass: Float = 0, mid: Float = 0, high: Float = 0, level: Float = 0
    var onset = false
    var present = false
}

final class Analyzer {
    static let N = 2048
    static let bandCount = 64
    private let log2n = vDSP_Length(11)
    private let setup: FFTSetup
    private var window = [Float](repeating: 0, count: N)
    private var frame = [Float](repeating: 0, count: N)
    private var real = [Float](repeating: 0, count: N / 2)
    private var imag = [Float](repeating: 0, count: N / 2)
    private var mags = [Float](repeating: 0, count: N / 2)
    private var dbs = [Float](repeating: 0, count: bandCount)
    private var bandLo = [Float](repeating: 0, count: bandCount)
    private var bandHi = [Float](repeating: 0, count: bandCount)
    private var bandC = [Float](repeating: 0, count: bandCount)
    private var bandSR: Double = 0
    private var peakDB: Float = 30
    private var lowHist = [Float](repeating: 0, count: 40)
    private var histFill = 0, histIdx = 0
    private var prevLow: Float = -100
    private var lastOnset: Double = -10
    private let ring: SampleRing
    private(set) var bands = [Float](repeating: 0, count: bandCount)

    init(ring: SampleRing) {
        self.ring = ring
        setup = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2))!
        vDSP_hann_window(&window, vDSP_Length(Self.N), Int32(vDSP_HANN_NORM))
    }

    deinit { vDSP_destroy_fftsetup(setup) }

    func reset() {
        peakDB = 30; histFill = 0; histIdx = 0; prevLow = -100; lastOnset = -10
        for i in bands.indices { bands[i] = 0 }
    }

    private func buildBands(sr: Double) {
        let fMin = 30.0, fMax = min(16000.0, sr * 0.45)
        let binHz = sr / Double(Self.N)
        for i in 0..<Self.bandCount {
            let f0 = fMin * pow(fMax / fMin, Double(i) / Double(Self.bandCount))
            let f1 = fMin * pow(fMax / fMin, Double(i + 1) / Double(Self.bandCount))
            bandLo[i] = Float(f0 / binHz)
            bandHi[i] = Float(f1 / binHz)
            bandC[i] = Float((f0 * f1).squareRoot())
        }
        bandSR = sr
    }

    func analyze(dt: Double, now: Double) -> AudioFrame {
        var out = AudioFrame()
        let (sr, fresh) = ring.latest(into: &frame)
        guard fresh, sr > 0 else {
            for i in bands.indices { bands[i] = 0 }
            peakDB = max(30, peakDB - Float(dt) * 1.5)
            return out
        }
        if sr != bandSR { buildBands(sr: sr) }
        let N = Self.N, half = N / 2

        var rms: Float = 0
        frame.withUnsafeBufferPointer { vDSP_rmsqv($0.baseAddress! + (N - 1024), 1, &rms, 1024) }
        let rmsDB = 20 * log10(rms + 1e-9)
        out.present = rmsDB > -62

        vDSP_vmul(frame, 1, window, 1, &frame, 1, vDSP_Length(N))
        real.withUnsafeMutableBufferPointer { rp in
            imag.withUnsafeMutableBufferPointer { ip in
                var split = DSPSplitComplex(realp: rp.baseAddress!, imagp: ip.baseAddress!)
                frame.withUnsafeBufferPointer { fp in
                    fp.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: half) { cp in
                        vDSP_ctoz(cp, 2, &split, 1, vDSP_Length(half))
                    }
                }
                vDSP_fft_zrip(setup, &split, 1, log2n, FFTDirection(FFT_FORWARD))
                split.imagp[0] = 0  // drop packed Nyquist
                vDSP_zvmags(&split, 1, &mags, 1, vDSP_Length(half))
            }
        }

        // log-spaced bands with pink-noise tilt compensation
        var maxDB: Float = -200
        for i in 0..<Self.bandCount {
            let lo = bandLo[i], hi = bandHi[i]
            var e: Float
            if hi - lo < 1 {
                let c = max(1, (lo + hi) * 0.5)
                let b = min(Int(c), half - 2)
                let fr = c - Float(b)
                e = mags[b] * (1 - fr) + mags[b + 1] * fr
            } else {
                let a = max(1, Int(lo)), b = min(half - 1, Int(hi.rounded(.up)))
                var s: Float = 0
                for k in a...max(a, b) { s += mags[k] }
                e = s / Float(max(1, b - a + 1))
            }
            var db = 10 * log10(e + 1e-12)
            db += 3.0 * log2(max(bandC[i], 50) / 200)
            dbs[i] = db
            maxDB = max(maxDB, db)
        }

        // automatic gain: track a slowly-releasing peak so quiet music still drives visuals
        if maxDB > peakDB { peakDB += (maxDB - peakDB) * 0.5 } else { peakDB -= Float(dt) * 1.5 }
        peakDB = max(peakDB, 28)
        let range: Float = 40
        var bSum: Float = 0, mSum: Float = 0, hSum: Float = 0, all: Float = 0
        var bN: Float = 0, mN: Float = 0, hN: Float = 0
        for i in 0..<Self.bandCount {
            var v = (dbs[i] - (peakDB - range)) / range
            v = min(max(v, 0), 1)
            v = out.present ? pow(v, 1.3) : 0
            bands[i] = v
            all += v
            let fc = bandC[i]
            if fc < 150 { bSum += v; bN += 1 }
            else if fc < 2000 { mSum += v; mN += 1 }
            else if fc < 12000 { hSum += v; hN += 1 }
        }
        out.bass = bN > 0 ? bSum / bN : 0
        out.mid = mN > 0 ? mSum / mN : 0
        out.high = hN > 0 ? hSum / hN : 0
        out.level = all / Float(Self.bandCount)

        // kick/onset detection on 40-150 Hz energy
        let binHz = Float(sr) / Float(N)
        let b0 = max(1, Int(40 / binHz)), b1 = max(b0, Int(150 / binHz))
        var le: Float = 0
        for k in b0...b1 { le += mags[k] }
        let ldb = 10 * log10(le + 1e-12)
        if histFill >= 10 {
            let n = Float(histFill)
            var mean: Float = 0
            for k in 0..<histFill { mean += lowHist[k] }
            mean /= n
            var varr: Float = 0
            for k in 0..<histFill { varr += (lowHist[k] - mean) * (lowHist[k] - mean) }
            let std = (varr / n).squareRoot()
            if out.present && ldb > mean + max(2.5, 1.4 * std) && ldb > peakDB - 20
                && ldb > prevLow && now - lastOnset > 0.28 {
                out.onset = true
                lastOnset = now
            }
        }
        lowHist[histIdx] = ldb
        histIdx = (histIdx + 1) % lowHist.count
        histFill = min(histFill + 1, lowHist.count)
        prevLow = ldb
        return out
    }
}

// MARK: - Sources

protocol AudioSource: AnyObject {
    var name: String { get }
    func start(_ done: @escaping (Bool) -> Void)
    func stop()
}

/// Everything the Mac is playing, via ScreenCaptureKit (needs Screen Recording permission).
final class SystemAudioSource: NSObject, AudioSource, SCStreamOutput, SCStreamDelegate {
    let name = "system audio"
    private let ring: SampleRing
    private var stream: SCStream?
    private let q = DispatchQueue(label: "smokemirrors.sck")
    private var mono = [Float]()

    init(ring: SampleRing) { self.ring = ring }

    func start(_ done: @escaping (Bool) -> Void) {
        guard CGPreflightScreenCaptureAccess() else { done(false); return }
        SCShareableContent.getExcludingDesktopWindows(false, onScreenWindowsOnly: false) { [weak self] content, err in
            guard let self, let content, let display = content.displays.first else {
                NSLog("SmokeMirrors: SCShareableContent failed: \(String(describing: err))")
                DispatchQueue.main.async { done(false) }
                return
            }
            let filter = SCContentFilter(display: display, excludingApplications: [], exceptingWindows: [])
            let cfg = SCStreamConfiguration()
            cfg.capturesAudio = true
            cfg.excludesCurrentProcessAudio = true
            cfg.sampleRate = 48000
            cfg.channelCount = 2
            cfg.width = 16
            cfg.height = 16
            cfg.minimumFrameInterval = CMTime(value: 1, timescale: 2)
            cfg.showsCursor = false
            cfg.queueDepth = 3
            let s = SCStream(filter: filter, configuration: cfg, delegate: self)
            do {
                try s.addStreamOutput(self, type: .screen, sampleHandlerQueue: self.q)
                try s.addStreamOutput(self, type: .audio, sampleHandlerQueue: self.q)
            } catch {
                NSLog("SmokeMirrors: addStreamOutput failed: \(error)")
                DispatchQueue.main.async { done(false) }
                return
            }
            s.startCapture { err in
                DispatchQueue.main.async {
                    if let err { NSLog("SmokeMirrors: startCapture failed: \(err)"); done(false) }
                    else { self.stream = s; done(true) }
                }
            }
        }
    }

    func stop() {
        stream?.stopCapture { _ in }
        stream = nil
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sb: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .audio, sb.isValid,
              let asbd = sb.formatDescription?.audioStreamBasicDescription,
              asbd.mFormatFlags & kAudioFormatFlagIsFloat != 0, asbd.mBitsPerChannel == 32 else { return }
        let frames = sb.numSamples
        guard frames > 0 else { return }
        if mono.count < frames { mono = [Float](repeating: 0, count: frames) }
        let nonInterleaved = asbd.mFormatFlags & kAudioFormatFlagIsNonInterleaved != 0
        let ch = max(1, Int(asbd.mChannelsPerFrame))
        try? sb.withAudioBufferList { abl, _ in
            mono.withUnsafeMutableBufferPointer { m in
                for i in 0..<frames { m[i] = 0 }
                if nonInterleaved {
                    let used = min(abl.count, ch)
                    for b in 0..<used {
                        guard let d = abl[b].mData?.assumingMemoryBound(to: Float.self) else { continue }
                        for i in 0..<frames { m[i] += d[i] }
                    }
                    if used > 1 { for i in 0..<frames { m[i] /= Float(used) } }
                } else if let d = abl[0].mData?.assumingMemoryBound(to: Float.self) {
                    for i in 0..<frames {
                        var s: Float = 0
                        for c in 0..<ch { s += d[i * ch + c] }
                        m[i] = s / Float(ch)
                    }
                }
                ring.push(m.baseAddress!, count: frames, sampleRate: asbd.mSampleRate)
            }
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        NSLog("SmokeMirrors: stream stopped: \(error)")
    }
}

/// Microphone / default input device (picks up music playing in the room).
final class MicSource: AudioSource {
    let name = "microphone"
    private let ring: SampleRing
    private var engine: AVAudioEngine?
    private var mono = [Float]()

    init(ring: SampleRing) { self.ring = ring }

    func start(_ done: @escaping (Bool) -> Void) {
        guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else { done(false); return }
        let engine = AVAudioEngine()
        let input = engine.inputNode
        let fmt = input.outputFormat(forBus: 0)
        guard fmt.sampleRate > 0, fmt.channelCount > 0 else { done(false); return }
        let ring = self.ring
        input.installTap(onBus: 0, bufferSize: 1024, format: fmt) { [weak self] buf, _ in
            guard let self, let chData = buf.floatChannelData else { return }
            let n = Int(buf.frameLength), c = Int(buf.format.channelCount)
            if c == 1 { ring.push(chData[0], count: n, sampleRate: fmt.sampleRate); return }
            if self.mono.count < n { self.mono = [Float](repeating: 0, count: n) }
            self.mono.withUnsafeMutableBufferPointer { m in
                for i in 0..<n {
                    var s: Float = 0
                    for k in 0..<c { s += chData[k][i] }
                    m[i] = s / Float(c)
                }
                ring.push(m.baseAddress!, count: n, sampleRate: fmt.sampleRate)
            }
        }
        do {
            try engine.start()
            self.engine = engine
            done(true)
        } catch {
            NSLog("SmokeMirrors: mic start failed: \(error)")
            input.removeTap(onBus: 0)
            done(false)
        }
    }

    func stop() {
        engine?.inputNode.removeTap(onBus: 0)
        engine?.stop()
        engine = nil
    }
}

/// Silent synthetic 124 bpm groove: for previews and snapshot renders.
final class DemoSynth {
    let sr: Double = 48000
    private var n = 0
    private var kickPhase = 0.0, bassPhase = 0.0
    private var seed: UInt32 = 12345

    private func noise() -> Double {
        seed = seed &* 1664525 &+ 1013904223
        return Double(seed >> 8) / Double(1 << 24) * 2 - 1
    }

    func render(_ count: Int) -> [Float] {
        var out = [Float](repeating: 0, count: count)
        let beat = 60.0 / 124.0
        let chord = [220.0, 261.63, 329.63, 392.0]
        let arp = [523.25, 659.25, 783.99, 1046.5, 1318.5]
        let bassNotes = [55.0, 55.0, 65.41, 49.0]
        for i in 0..<count {
            let t = Double(n + i) / sr
            let beatIdx = Int(t / beat)
            let bt = t - Double(beatIdx) * beat
            let breakdown = (beatIdx / 32) % 4 == 3 && beatIdx % 32 < 8   // short drop-out now and then
            var s = 0.0
            if !breakdown {
                let kf = 48 + 120 * exp(-bt * 28)
                kickPhase += 2 * .pi * kf / sr
                s += 0.9 * sin(kickPhase) * exp(-bt * 7)
                let ht = (t + beat / 2).truncatingRemainder(dividingBy: beat)
                s += 0.18 * noise() * exp(-ht * 45)
                if beatIdx % 2 == 1 { s += (0.35 * noise() + 0.2 * sin(2 * .pi * 185 * bt)) * exp(-bt * 16) }
            }
            let st = t.truncatingRemainder(dividingBy: beat / 4)
            s += 0.05 * noise() * exp(-st * 90)
            let duck = breakdown ? 1.0 : 1 - exp(-bt * 8)
            bassPhase += 2 * .pi * bassNotes[(beatIdx / 4) % 4] / sr
            s += 0.30 * duck * (sin(bassPhase) + 0.3 * sin(2 * bassPhase) + 0.15 * sin(3 * bassPhase))
            for (k, f) in chord.enumerated() { s += 0.035 * duck * sin(2 * .pi * f * t + Double(k)) }
            let six = Int(t / (beat / 4))
            s += 0.07 * sin(2 * .pi * arp[six % arp.count] * t) * exp(-st * 12)
            out[i] = Float(s * 0.5)
        }
        n += count
        return out
    }
}

final class DemoSource: AudioSource {
    let name = "demo beat"
    private let ring: SampleRing
    private let synth = DemoSynth()
    private var timer: Timer?

    init(ring: SampleRing) { self.ring = ring }

    func start(_ done: @escaping (Bool) -> Void) {
        timer = Timer.scheduledTimer(withTimeInterval: 0.01, repeats: true) { [weak self] _ in
            guard let self else { return }
            let s = self.synth.render(480)
            s.withUnsafeBufferPointer { self.ring.push($0.baseAddress!, count: s.count, sampleRate: self.synth.sr) }
        }
        done(true)
    }

    func stop() { timer?.invalidate(); timer = nil }
}
