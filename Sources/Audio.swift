import Foundation
import Accelerate
import AVFoundation
import CoreMedia
import QuartzCore
import ScreenCaptureKit

// MARK: - Sample ring (stereo, thread-safe)

final class SampleRing {
    private var bufL: [Float]
    private var bufR: [Float]
    private var w = 0
    private let lock = NSLock()
    private var sr: Double = 48000
    private var lastPush: Double = 0

    init(capacity: Int = 1 << 14) {
        bufL = [Float](repeating: 0, count: capacity)
        bufR = [Float](repeating: 0, count: capacity)
    }

    /// Mono input: both channels get the same samples (side = 0, so stereo analysis stays neutral).
    func push(_ src: UnsafePointer<Float>, count: Int, sampleRate: Double) {
        push(left: src, right: src, count: count, sampleRate: sampleRate)
    }

    func push(left: UnsafePointer<Float>, right: UnsafePointer<Float>, count: Int, sampleRate: Double) {
        lock.lock(); defer { lock.unlock() }
        sr = sampleRate
        lastPush = CACurrentMediaTime()
        let cap = bufL.count
        var n = count, l = left, r = right
        if n > cap { l += n - cap; r += n - cap; n = cap }
        let first = min(n, cap - w)
        for (buf, src) in [(0, l), (1, r)] {
            func put(_ b: inout [Float]) {
                b.withUnsafeMutableBufferPointer { bp in
                    (bp.baseAddress! + w).update(from: src, count: first)
                    if n > first { bp.baseAddress!.update(from: src + first, count: n - first) }
                }
            }
            if buf == 0 { put(&bufL) } else { put(&bufR) }
        }
        w = (w + n) % cap
    }

    private func copyNewest(_ b: [Float], _ o: UnsafeMutablePointer<Float>, _ n: Int) {
        let cap = b.count
        let start = (w - n + cap) % cap
        let first = min(n, cap - start)
        b.withUnsafeBufferPointer { bp in
            o.update(from: bp.baseAddress! + start, count: first)
            if n > first { (o + first).update(from: bp.baseAddress!, count: n - first) }
        }
    }

    /// Copies the newest `mid.count` samples as mid (L+R)/2 and side (L-R)/2. Returns (sampleRate, isFresh).
    func latest(mid: inout [Float], side: inout [Float]) -> (Double, Bool) {
        lock.lock(); defer { lock.unlock() }
        let n = mid.count
        mid.withUnsafeMutableBufferPointer { m in
            side.withUnsafeMutableBufferPointer { s in
                copyNewest(bufL, m.baseAddress!, n)
                copyNewest(bufR, s.baseAddress!, n)
                for i in 0..<n {
                    let l = m[i], r = s[i]
                    m[i] = (l + r) * 0.5
                    s[i] = (l - r) * 0.5
                }
            }
        }
        return (sr, CACurrentMediaTime() - lastPush < 0.3)
    }

    /// Copies the newest `out.count` samples of the mid signal (L+R)/2.
    func latest(into out: inout [Float]) -> (Double, Bool) {
        lock.lock(); defer { lock.unlock() }
        let n = out.count
        var tmp = [Float](repeating: 0, count: n)
        out.withUnsafeMutableBufferPointer { o in
            tmp.withUnsafeMutableBufferPointer { t in
                copyNewest(bufL, o.baseAddress!, n)
                copyNewest(bufR, t.baseAddress!, n)
                for i in 0..<n { o[i] = (o[i] + t[i]) * 0.5 }
            }
        }
        return (sr, CACurrentMediaTime() - lastPush < 0.3)
    }

    func clear() {
        lock.lock(); defer { lock.unlock() }
        for i in bufL.indices { bufL[i] = 0; bufR[i] = 0 }
        lastPush = 0
    }
}

// MARK: - Analyzer (FFT -> 64 log bands, bass/mid/high, onsets, stereo image)

struct AudioFrame {
    var bass: Float = 0, mid: Float = 0, high: Float = 0, level: Float = 0
    var onset = false
    var present = false
    // stereo image: pan per register (-1 left ... 1 right) and width (0 mono ... 1 very wide)
    var panB: Float = 0, panM: Float = 0, panH: Float = 0, width: Float = 0
    // absolute levels before the auto-gain (dB), for the song-structure detector
    var rmsDB: Float = -120, bassDB: Float = -120, highDB: Float = -120, centroid: Float = 0
}

final class Analyzer {
    static let N = 2048
    static let bandCount = 64
    private let log2n = vDSP_Length(11)
    private let setup: FFTSetup
    private var window = [Float](repeating: 0, count: N)
    private var frame = [Float](repeating: 0, count: N)
    private var sideFrame = [Float](repeating: 0, count: N)
    private var real = [Float](repeating: 0, count: N / 2)
    private var imag = [Float](repeating: 0, count: N / 2)
    private var realS = [Float](repeating: 0, count: N / 2)
    private var imagS = [Float](repeating: 0, count: N / 2)
    private var mags = [Float](repeating: 0, count: N / 2)
    private(set) var dbs = [Float](repeating: -120, count: bandCount)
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
    private(set) var pans = [Float](repeating: 0, count: bandCount)
    var centers: [Float] { bandC }

    init(ring: SampleRing) {
        self.ring = ring
        setup = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2))!
        vDSP_hann_window(&window, vDSP_Length(Self.N), Int32(vDSP_HANN_NORM))
    }

    deinit { vDSP_destroy_fftsetup(setup) }

    func reset() {
        peakDB = 30; histFill = 0; histIdx = 0; prevLow = -100; lastOnset = -10
        for i in bands.indices { bands[i] = 0; pans[i] = 0; dbs[i] = -120 }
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

    private func fft(_ input: inout [Float], _ re: inout [Float], _ im: inout [Float]) {
        let half = Self.N / 2
        vDSP_vmul(input, 1, window, 1, &input, 1, vDSP_Length(Self.N))
        re.withUnsafeMutableBufferPointer { rp in
            im.withUnsafeMutableBufferPointer { ip in
                var split = DSPSplitComplex(realp: rp.baseAddress!, imagp: ip.baseAddress!)
                input.withUnsafeBufferPointer { fp in
                    fp.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: half) { cp in
                        vDSP_ctoz(cp, 2, &split, 1, vDSP_Length(half))
                    }
                }
                vDSP_fft_zrip(setup, &split, 1, log2n, FFTDirection(FFT_FORWARD))
                split.imagp[0] = 0  // drop packed Nyquist
            }
        }
    }

    func analyze(dt: Double, now: Double) -> AudioFrame {
        var out = AudioFrame()
        let (sr, fresh) = ring.latest(mid: &frame, side: &sideFrame)
        guard fresh, sr > 0 else {
            for i in bands.indices { bands[i] = 0; pans[i] = 0; dbs[i] = -120 }
            peakDB = max(30, peakDB - Float(dt) * 1.5)
            return out
        }
        if sr != bandSR { buildBands(sr: sr) }
        let N = Self.N, half = N / 2

        var rms: Float = 0, sideRMS: Float = 0
        frame.withUnsafeBufferPointer { vDSP_rmsqv($0.baseAddress! + (N - 1024), 1, &rms, 1024) }
        sideFrame.withUnsafeBufferPointer { vDSP_rmsqv($0.baseAddress! + (N - 1024), 1, &sideRMS, 1024) }
        let rmsDB = 20 * log10(rms + 1e-9)
        out.present = rmsDB > -62
        out.rmsDB = rmsDB

        fft(&frame, &real, &imag)
        real.withUnsafeMutableBufferPointer { rp in
            imag.withUnsafeMutableBufferPointer { ip in
                var split = DSPSplitComplex(realp: rp.baseAddress!, imagp: ip.baseAddress!)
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
        var bP: Float = 0, hP: Float = 0, cNum: Float = 0, cDen: Float = 0
        for i in 0..<Self.bandCount {
            var v = (dbs[i] - (peakDB - range)) / range
            v = min(max(v, 0), 1)
            v = out.present ? pow(v, 1.3) : 0
            bands[i] = v
            all += v
            let fc = bandC[i]
            let pw = pow(10, dbs[i] / 10)
            if fc > 150 { cNum += pw * log2(fc / 30); cDen += pw }       // brightness above the bass
            if fc < 150 { bSum += v; bN += 1; bP += pw }
            else if fc < 2000 { mSum += v; mN += 1 }
            else if fc < 12000 { hSum += v; hN += 1; hP += pw }
        }
        out.bass = bN > 0 ? bSum / bN : 0
        out.mid = mN > 0 ? mSum / mN : 0
        out.high = hN > 0 ? hSum / hN : 0
        out.level = all / Float(Self.bandCount)
        out.bassDB = 10 * log10(bP / max(1, bN) + 1e-12)
        out.highDB = 10 * log10(hP / max(1, hN) + 1e-12)
        out.centroid = cDen > 0 ? cNum / cDen : 0

        // stereo image from one more FFT of the side signal: X_L = X_M + X_S, X_R = X_M - X_S
        if sideRMS > 1e-6 && sideRMS > rms * 0.003 {
            fft(&sideFrame, &realS, &imagS)
            var pw: [Float] = [0, 0, 0], pn: [Float] = [0, 0, 0]
            var wNum: Float = 0, wDen: Float = 0
            for i in 0..<Self.bandCount {
                let lo = bandLo[i], hi = bandHi[i]
                let a: Int, b: Int
                if hi - lo < 1 { a = min(max(1, Int(((lo + hi) * 0.5).rounded())), half - 1); b = a }
                else { a = max(1, Int(lo)); b = max(a, min(half - 1, Int(hi.rounded(.up)))) }
                var el: Float = 0, er: Float = 0, es: Float = 0, em: Float = 0
                for k in a...b {
                    let rm = real[k], im = imag[k], rs = realS[k], iS = imagS[k]
                    let lr = rm + rs, li = im + iS, rr = rm - rs, ri = im - iS
                    el += lr * lr + li * li; er += rr * rr + ri * ri
                    es += rs * rs + iS * iS; em += rm * rm + im * im
                }
                let pan = (er - el) / (er + el + 1e-12)
                pans[i] = pan
                let wgt = bands[i] + 1e-3
                let fc = bandC[i]
                let reg = fc < 150 ? 0 : (fc < 2000 ? 1 : 2)
                pw[reg] += wgt; pn[reg] += wgt * pan
                if fc > 150 && fc < 12000 { wNum += wgt * es / (em + es + 1e-12); wDen += wgt }
            }
            out.panB = pn[0] / pw[0]; out.panM = pn[1] / pw[1]; out.panH = pn[2] / pw[2]
            out.width = wDen > 0 ? min(1, 2 * wNum / wDen) : 0
        } else {
            for i in pans.indices { pans[i] = 0 }
        }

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
    private var left = [Float](), right = [Float]()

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
        if left.count < frames {
            left = [Float](repeating: 0, count: frames)
            right = [Float](repeating: 0, count: frames)
        }
        let nonInterleaved = asbd.mFormatFlags & kAudioFormatFlagIsNonInterleaved != 0
        let ch = max(1, Int(asbd.mChannelsPerFrame))
        try? sb.withAudioBufferList { abl, _ in
            left.withUnsafeMutableBufferPointer { l in
                right.withUnsafeMutableBufferPointer { r in
                    if nonInterleaved {
                        guard let d0 = abl[0].mData?.assumingMemoryBound(to: Float.self) else { return }
                        let d1 = (min(abl.count, ch) > 1 ? abl[1].mData?.assumingMemoryBound(to: Float.self) : nil) ?? d0
                        for i in 0..<frames { l[i] = d0[i]; r[i] = d1[i] }
                    } else if let d = abl[0].mData?.assumingMemoryBound(to: Float.self) {
                        let c1 = ch > 1 ? 1 : 0
                        for i in 0..<frames { l[i] = d[i * ch]; r[i] = d[i * ch + c1] }
                    } else { return }
                    ring.push(left: l.baseAddress!, right: r.baseAddress!, count: frames, sampleRate: asbd.mSampleRate)
                }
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

/// Silent synthetic 124 bpm stereo "song" for previews and snapshot renders. Each time round (160 beats):
/// groove 64, breakdown 32 (no kick or bass), build 32 (accelerating snare roll, noise riser, no bass),
/// drop 64. Then it moves to a new key. Chords change every bar; hats sit right, the arp ping-pongs, the
/// pad is wide.
final class DemoSynth {
    let sr: Double = 48000
    static let bpm = 124.0
    static let cycleBeats = 160
    static let keys: [(tonic: Int, minor: Bool)] = [(9, true), (2, false), (4, true), (0, false), (7, false)]
    private var n = 0
    private var kickPhase = 0.0, bassPhase = 0.0, sweepPhase = 0.0
    private var padPhase = [Double](repeating: 0, count: 6)
    private var arpPhase = 0.0
    private var prevNoise = 0.0
    private var seed: UInt32 = 12345

    private func noise() -> Double {
        seed = seed &* 1664525 &+ 1013904223
        return Double(seed >> 8) / Double(1 << 24) * 2 - 1
    }
    private static func hz(_ midi: Double) -> Double { 440 * pow(2, (midi - 69) / 12) }

    /// Where the song is at time t: (section name, key, chord root pitch class, chord is minor).
    static func describe(_ t: Double) -> (section: String, tonic: Int, minor: Bool, root: Int, chordMinor: Bool) {
        let beatIdx = Int(t / (60 / bpm))
        let cyc = beatIdx / cycleBeats, cb = beatIdx % cycleBeats
        let key = keys[cyc % keys.count]
        let section = cb < 64 ? "groove" : cb < 96 ? "breakdown" : cb < 128 ? "build" : "drop"
        let bar = (cb / 4) % 4
        let roots = key.minor ? [0, 8, 3, 10] : [0, 7, 9, 5]
        let qual = key.minor ? [true, false, false, false] : [false, false, true, false]
        return (section, key.tonic, key.minor, (key.tonic + roots[bar]) % 12, qual[bar])
    }

    func render(_ count: Int) -> (l: [Float], r: [Float]) {
        var outL = [Float](repeating: 0, count: count), outR = [Float](repeating: 0, count: count)
        let beat = 60.0 / Self.bpm
        for i in 0..<count {
            let t = Double(n + i) / sr
            let beatIdx = Int(t / beat)
            let bt = t - Double(beatIdx) * beat
            let cb = beatIdx % Self.cycleBeats
            let d = Self.describe(t)
            let full = d.section == "groove" || d.section == "drop"
            let third = d.chordMinor ? 3.0 : 4.0
            var l = 0.0, r = 0.0
            func both(_ x: Double) { l += x; r += x }

            if full {
                let kf = 48 + 120 * exp(-bt * 28)
                kickPhase += 2 * .pi * kf / sr
                both(0.9 * sin(kickPhase) * exp(-bt * 7))
                let ht = (t + beat / 2).truncatingRemainder(dividingBy: beat)
                let hat = 0.18 * noise() * exp(-ht * 45)
                l += hat * 0.35; r += hat                                       // hats sit right
                if beatIdx % 2 == 1 { both((0.35 * noise() + 0.2 * sin(2 * .pi * 185 * bt)) * exp(-bt * 16)) }
                let duck = 1 - exp(-bt * 8)
                bassPhase += 2 * .pi * Self.hz(33 + Double((d.root + 3) % 12)) / sr
                let bassAmp = d.section == "drop" ? 0.36 : 0.30
                both(bassAmp * duck * (sin(bassPhase) + 0.3 * sin(2 * bassPhase) + 0.15 * sin(3 * bassPhase)))
                if cb == 128 && bt < 1.5 { both(0.25 * noise() * exp(-bt * 2.5)) }   // crash on the drop
            }
            if d.section == "build" {
                let k = cb - 96                                                  // 0..31
                let sub = [1.0, 2.0, 4.0, 8.0][min(3, k / 8)]
                let st = bt.truncatingRemainder(dividingBy: beat / sub)
                let amp = 0.12 + 0.28 * Double(k) / 32
                both((0.35 * noise() + 0.2 * sin(2 * .pi * 185 * st)) * exp(-st * 40) * amp * 2.2)
                let prog = (Double(k) + bt / beat) / 32                          // 0..1 through the build
                let nz = noise()
                let bright = nz - prevNoise                                      // crude high-pass: a hiss that rises
                prevNoise = nz
                let rise = 0.02 + 0.22 * prog * prog
                l += bright * rise * (1 - prog * 0.6); r += bright * rise * (0.4 + prog * 0.6)
                sweepPhase += 2 * .pi * (200 * pow(10, prog)) / sr               // 200 Hz -> 2 kHz
                both(0.05 * prog * sin(sweepPhase))
            }
            // pad: the chord, detuned a little differently left and right
            let padAmp = full ? 0.035 : 0.06
            let padDuck = full ? 1 - exp(-bt * 8) : 1.0
            let notes = [57 + Double((d.root + 3) % 12), 57 + Double((d.root + 3) % 12) + third,
                         57 + Double((d.root + 3) % 12) + 7]
            for (v, m) in notes.enumerated() {
                padPhase[v] += 2 * .pi * Self.hz(m) * 1.002 / sr
                padPhase[v + 3] += 2 * .pi * Self.hz(m) * 0.998 / sr
                l += padAmp * padDuck * sin(padPhase[v])
                r += padAmp * padDuck * sin(padPhase[v + 3])
            }
            // arp: chord tones, ping-ponging left and right
            let six = Int(t / (beat / 4))
            let st = t.truncatingRemainder(dividingBy: beat / 4)
            let arpNote = 72 + Double(d.root) + [0, third, 7, 12][six % 4]
            arpPhase += 2 * .pi * Self.hz(arpNote) / sr
            let arp = (d.section == "build" ? 0.04 : 0.07) * sin(arpPhase) * exp(-st * 12)
            if six % 2 == 0 { l += arp; r += arp * 0.25 } else { l += arp * 0.25; r += arp }
            outL[i] = Float(l * 0.5); outR[i] = Float(r * 0.5)
        }
        n += count
        return (outL, outR)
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
            s.l.withUnsafeBufferPointer { l in
                s.r.withUnsafeBufferPointer { r in
                    self.ring.push(left: l.baseAddress!, right: r.baseAddress!, count: s.l.count, sampleRate: self.synth.sr)
                }
            }
        }
        done(true)
    }

    func stop() { timer?.invalidate(); timer = nil }
}
