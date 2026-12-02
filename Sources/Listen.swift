import Foundation
import Accelerate

// Listening beyond loudness: harmony (key and chord) and song structure (builds, drops, sections).
// Notes and sources in PLAN.md.

// MARK: - Harmony: chroma -> key (Krumhansl-Schmuckler) and chord (Fujishima templates)

final class Harmony {
    static let N = 8192                                   // 5.9 Hz bins at 48 kHz: enough to resolve semitones
    private let log2n = vDSP_Length(13)
    private let setup: FFTSetup
    private let ring: SampleRing
    private var window = [Float](repeating: 0, count: N)
    private var frame = [Float](repeating: 0, count: N)
    private var real = [Float](repeating: 0, count: N / 2)
    private var imag = [Float](repeating: 0, count: N / 2)
    private var mags = [Float](repeating: 0, count: N / 2)
    private var binPC = [Int](repeating: -1, count: N / 2)
    private var binW = [Float](repeating: 0, count: N / 2)
    private var kLo = 1, kHi = 1
    private var binSR: Double = 0
    private var lastRun: Double = -1

    private(set) var chroma = [Float](repeating: 0, count: 12)   // fast (~0.6 s): chords, and the novelty features
    private var slow = [Float](repeating: 0, count: 12)          // slow (~10 s): the key
    private(set) var tonal: Float = 0                            // how peaky (pitched) the spectrum is
    // key
    private(set) var key = 9, minor = true
    private(set) var keyConf: Float = 0
    private var haveKey = false
    private var candKey = -1
    private var candSince: Double = 0
    // chord
    private(set) var chordRoot = 9, chordMinor = true
    private(set) var chordConf: Float = 0
    private var chordCand = -1
    private var chordCandSince: Double = 0

    var onChange: ((String) -> Void)?

    // Krumhansl-Kessler probe-tone profiles
    private static let majorP: [Float] = [6.35, 2.23, 3.48, 2.33, 4.38, 4.09, 2.52, 5.19, 2.39, 3.66, 2.29, 2.88]
    private static let minorP: [Float] = [6.33, 2.68, 3.52, 5.38, 2.60, 3.53, 2.54, 4.75, 3.98, 2.69, 3.34, 3.17]
    static let names = ["C", "C#", "D", "Eb", "E", "F", "F#", "G", "Ab", "A", "Bb", "B"]

    init(ring: SampleRing) {
        self.ring = ring
        setup = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2))!
        vDSP_hann_window(&window, vDSP_Length(Self.N), Int32(vDSP_HANN_NORM))
    }
    deinit { vDSP_destroy_fftsetup(setup) }

    func reset() {
        for i in 0..<12 { chroma[i] = 0; slow[i] = 0 }
        keyConf = 0; haveKey = false; candKey = -1; chordConf = 0; chordCand = -1; tonal = 0; lastRun = -1
    }

    var keyName: String { "\(Self.names[key]) \(minor ? "minor" : "major")" }
    var chordName: String { "\(Self.names[chordRoot])\(chordMinor ? "m" : "")" }

    private static func fifths(_ pc: Int) -> Int { (pc * 7) % 12 }           // C 0, G 1, D 2, A 3, ...
    private static func relMajor(_ pc: Int, _ minor: Bool) -> Int { minor ? (pc + 3) % 12 : pc }

    /// Base hue for the key: Scriabin's circle of fifths. sgPal() runs red -> orange -> yellow as t decreases,
    /// so C is red, G orange, D yellow... A minor shares C major's colour (same notes).
    var keyHue: Float { -Float(Self.fifths(Self.relMajor(key, minor))) / 12 }

    /// A small sway for the current chord: its distance from the key around the circle of fifths.
    var chordSway: Float {
        var d = Self.fifths(Self.relMajor(chordRoot, chordMinor)) - Self.fifths(Self.relMajor(key, minor))
        d = ((d + 6) % 12 + 12) % 12 - 6
        return -0.03 * Float(max(-3, min(3, d)))
    }

    private func buildBins(sr: Double) {
        let half = Self.N / 2
        kLo = max(1, Int(100 * Double(Self.N) / sr))
        kHi = min(half - 1, Int(4200 * Double(Self.N) / sr))
        for k in 0..<half {
            binPC[k] = -1; binW[k] = 0
            guard k >= kLo && k <= kHi else { continue }
            let f = Double(k) * sr / Double(Self.N)
            let midi = 69 + 12 * log2(f / 440)
            let near = midi.rounded()
            let frac = abs(midi - near)
            let w = max(0, 1 - frac * 2.5)                               // tuning-tolerant; nothing past 0.4 semitone
            if w > 0 { binPC[k] = ((Int(near) % 12) + 12) % 12; binW[k] = Float(w) }
        }
        binSR = sr
    }

    /// Runs about ten times a second.
    func update(now: Double) {
        if lastRun >= 0 && now - lastRun < 0.1 { return }
        let dt = lastRun < 0 ? 0.1 : min(0.5, now - lastRun)
        lastRun = now
        let (sr, fresh) = ring.latest(into: &frame)
        guard fresh, sr > 0 else {
            keyConf += (0 - keyConf) * Float(1 - exp(-dt / 4))
            return
        }
        if sr != binSR { buildBins(sr: sr) }
        var rms: Float = 0
        vDSP_rmsqv(frame, 1, &rms, vDSP_Length(Self.N))
        guard rms > 1e-4 else { keyConf += (0 - keyConf) * Float(1 - exp(-dt / 4)); return }

        let half = Self.N / 2
        vDSP_vmul(frame, 1, window, 1, &frame, 1, vDSP_Length(Self.N))
        real.withUnsafeMutableBufferPointer { rp in
            imag.withUnsafeMutableBufferPointer { ip in
                var split = DSPSplitComplex(realp: rp.baseAddress!, imagp: ip.baseAddress!)
                frame.withUnsafeBufferPointer { fp in
                    fp.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: half) { cp in
                        vDSP_ctoz(cp, 2, &split, 1, vDSP_Length(half))
                    }
                }
                vDSP_fft_zrip(setup, &split, 1, log2n, FFTDirection(FFT_FORWARD))
                split.imagp[0] = 0
                vDSP_zvabs(&split, 1, &mags, 1, vDSP_Length(half))
            }
        }

        // peak emphasis (magnitude above the local mean) suppresses drums and noise; then log-compress
        let R = 8
        var cum = [Float](repeating: 0, count: half + 1)
        for k in 0..<half { cum[k + 1] = cum[k] + mags[k] }
        var pcp = [Float](repeating: 0, count: 12)
        var sumMag: Float = 0, sumPeak: Float = 0, maxPeak: Float = 1e-12
        var peaks = [Float](repeating: 0, count: kHi + 1)
        for k in kLo...kHi {
            let lo = max(0, k - R), hi = min(half, k + R + 1)
            let mean = (cum[hi] - cum[lo]) / Float(hi - lo)
            let pk = max(0, mags[k] - 1.2 * mean)
            peaks[k] = pk
            sumMag += mags[k]; sumPeak += pk
            maxPeak = max(maxPeak, pk)
        }
        for k in kLo...kHi where binPC[k] >= 0 && peaks[k] > 0 {
            pcp[binPC[k]] += binW[k] * log(1 + 50 * peaks[k] / maxPeak)
        }
        let mx = pcp.max() ?? 0
        let ton = sumMag > 0 ? min(1, 3 * sumPeak / sumMag) : 0
        tonal += (ton - tonal) * Float(1 - exp(-dt / 1.0))
        guard mx > 1e-6 else { return }
        for i in 0..<12 { pcp[i] /= mx }

        let af = Float(1 - exp(-dt / 0.6))
        let asl = Float(1 - exp(-dt / 10)) * min(1, ton * 3)
        for i in 0..<12 {
            chroma[i] += (pcp[i] - chroma[i]) * af
            slow[i] += (pcp[i] - slow[i]) * asl
        }

        // key: best Pearson correlation with the 24 rotated profiles
        func corr(_ x: [Float], _ prof: [Float], _ rot: Int) -> Float {
            var mx: Float = 0, mp: Float = 0
            for i in 0..<12 { mx += x[i]; mp += prof[i] }
            mx /= 12; mp /= 12
            var sxy: Float = 0, sxx: Float = 0, syy: Float = 0
            for i in 0..<12 {
                let dx = x[(i + rot) % 12] - mx, dy = prof[i] - mp
                sxy += dx * dy; sxx += dx * dx; syy += dy * dy
            }
            return sxy / max(1e-9, (sxx * syy).squareRoot())
        }
        var best = -2 as Float, bestK = 0, cur: Float = -2
        for k in 0..<24 {
            let r = corr(slow, k < 12 ? Self.majorP : Self.minorP, k % 12)
            if r > best { best = r; bestK = k }
            if k == key + (minor ? 12 : 0) { cur = r }
        }
        if !haveKey {
            if best > 0.5 { setKey(bestK); haveKey = true }
        } else if bestK != key + (minor ? 12 : 0) {
            if candKey != bestK { candKey = bestK; candSince = now }
            if now - candSince >= 4 && best - cur > 0.02 { setKey(bestK); candKey = -1 }
        } else {
            candKey = -1
        }
        let confT: Float = haveKey ? smooth(0.35, 0.75, cur > -2 ? max(cur, best - 0.05) : best) * min(1, tonal * 2.5) : 0
        keyConf += (confT - keyConf) * Float(1 - exp(-dt / 2))

        // chord: cosine against the 24 major/minor triads, held for half a second before it counts
        var norm: Float = 0
        for i in 0..<12 { norm += chroma[i] * chroma[i] }
        norm = max(1e-9, norm.squareRoot())
        var cBest: Float = -1, cK = 0
        for k in 0..<24 {
            let root = k % 12, third = k < 12 ? 4 : 3
            let sc = (chroma[root] + chroma[(root + third) % 12] + chroma[(root + 7) % 12]) / (norm * 1.7320508)
            if sc > cBest { cBest = sc; cK = k }
        }
        if cK != chordRoot + (chordMinor ? 12 : 0) {
            if chordCand != cK { chordCand = cK; chordCandSince = now }
            if now - chordCandSince >= 0.5 {
                chordRoot = cK % 12; chordMinor = cK >= 12; chordCand = -1
                onChange?("chord \(chordName)")
            }
        } else {
            chordCand = -1
        }
        chordConf = cBest
    }

    private func setKey(_ k: Int) {
        key = k % 12; minor = k >= 12
        onChange?("key \(keyName)")
    }

    private func smooth(_ a: Float, _ b: Float, _ x: Float) -> Float {
        let t = min(max((x - a) / (b - a), 0), 1)
        return t * t * (3 - 2 * t)
    }
}

// MARK: - Structure: builds, drops, breakdowns and section boundaries, all causal

final class Structure {
    enum Event { case drop(Float), boundary(Float), newSong }
    enum Section: String { case quiet, groove, breakdown, build }

    private(set) var section: Section = .quiet
    private(set) var tension: Float = 0          // rises through a build
    private(set) var calm: Float = 0             // breakdowns and quiet passages
    private(set) var novelty: Float = 0

    private var bassF: Float = -120, bassSlow: Float = -120, bassRef: Float = -120
    private var lastReduced: Double = -100
    var debug = false
    private(set) var debugLine = ""
    private var hiF: Float = -120, hiS: Float = -120, lvF: Float = -120, lvS: Float = -120
    private var fluxF: Float = 0, fluxS: Float = 0, centF: Float = 0, centS: Float = 0
    private var prevDB = [Float](repeating: -120, count: Analyzer.bandCount)
    private var warm = 0.0
    private var lastKick: Double = -100
    private var lowSince: Double?
    private var silentSince: Double?
    private var heardMusic = false
    private var lastDrop: Double = -100, lastBoundary: Double = -100
    // novelty (a causal half of Foote's checkerboard kernel)
    private var hopAcc = [Float](repeating: 0, count: 22), hopN = 0
    private var lastHop: Double = 0
    private var hops: [[Float]] = []
    private var novHist: [Float] = []

    func reset() {
        section = .quiet; tension = 0; calm = 0; novelty = 0
        bassF = -120; bassSlow = -120; bassRef = -120; lastReduced = -100; hiF = -120; hiS = -120; lvF = -120; lvS = -120
        fluxF = 0; fluxS = 0; centF = 0; centS = 0; warm = 0
        for i in prevDB.indices { prevDB[i] = -120 }
        lastKick = -100; lowSince = nil; silentSince = nil; heardMusic = false
        lastDrop = -100; lastBoundary = -100
        for i in hopAcc.indices { hopAcc[i] = 0 }
        hopN = 0; lastHop = 0; hops.removeAll(); novHist.removeAll()
    }

    private func relearn() {
        bassRef = bassF; hiS = hiF; lvS = lvF; fluxS = fluxF; centS = centF
        hops.removeAll(); lowSince = nil; tension = 0; warm = 0
    }

    func update(_ f: AudioFrame, dbs: [Float], centers: [Float], chroma: [Float], dt: Double, now: Double) -> Event? {
        let fdt = Float(dt)
        func a(_ tau: Float) -> Float { 1 - exp(-fdt / tau) }
        var event: Event?

        guard f.present else {
            if silentSince == nil { silentSince = now }
            section = .quiet
            tension += (0 - tension) * a(1.5)
            calm += (0 - calm) * a(1.0)
            return nil
        }
        if let s = silentSince {
            silentSince = nil
            if heardMusic && now - s >= 1.0 { event = .newSong; relearn() }
        }
        heardMusic = true
        warm += dt

        // envelopes (absolute dB, before the visual auto-gain)
        bassF += (f.bassDB - bassF) * a(0.12)
        bassSlow += (f.bassDB - bassSlow) * a(2.0)
        // "full bass" reference: learns quickly, forgets slowly (at most 0.2 dB/s, so a long breakdown stays a breakdown)
        if bassF > bassRef { bassRef += (bassF - bassRef) * a(1.0) }
        else { bassRef -= min((bassRef - bassF) * a(45), 0.2 * fdt) }
        hiF += (f.highDB - hiF) * a(1.0); hiS += (f.highDB - hiS) * a(6)
        lvF += (f.rmsDB - lvF) * a(1.0); lvS += (f.rmsDB - lvS) * a(8)
        centF += (f.centroid - centF) * a(1.0); centS += (f.centroid - centS) * a(6)
        var flux: Float = 0, fluxN: Float = 0
        for i in 0..<dbs.count where centers[i] > 300 {
            flux += max(0, dbs[i] - prevDB[i]); fluxN += 1
            prevDB[i] = dbs[i]
        }
        flux = flux / max(1, fluxN) * Float(1.0 / 60.0 / max(dt, 1e-3))
        fluxF += (flux - fluxF) * a(1.5); fluxS += (flux - fluxS) * a(8)
        if f.onset { lastKick = now }

        let deficit = bassRef - bassF
        let reduced = warm > 3 && (deficit > 9 || (now - lastKick > 2.5 && deficit > 5))
        let rise = min(max((hiF - hiS) / 4, 0), 1) * 0.35
                 + min(max((centF - centS) / 0.3, 0), 1) * 0.2
                 + min(max((fluxF - fluxS) / max(0.05, fluxS), 0), 1) * 0.25
                 + min(max((lvF - lvS) / 4, 0), 1) * 0.2

        // the drop: after a stretch without it, the bass comes back all at once (a jump, not a snare roll's creep)
        if reduced { lastReduced = now; if lowSince == nil { lowSince = now } }
        else if now - lastReduced > 6 { lowSince = nil }
        if let ls = lowSince, now - ls >= 4, bassF - bassSlow > 6, bassF > bassRef - 6, now - lastKick < 0.5,
           now - lastDrop > 10 {
            event = event ?? .drop(0.4 + 0.6 * tension)
            lastDrop = now
            lowSince = nil
            lastReduced = -100
            tension = 0
        } else if lowSince != nil {
            tension += fdt * (0.2 * max(0, rise - 0.25) - 0.01)
        } else {
            tension += fdt * (0.05 * rise - 0.06)
            tension = min(tension, 0.4)
        }
        tension = min(max(tension, 0), 1)
        let calmT: Float = (lowSince != nil && tension < 0.3 && rise < 0.3) || lvF < lvS - 8 ? 1 : 0
        calm += (calmT - calm) * a(calmT > calm ? 3 : 1)
        section = lowSince != nil ? (tension > 0.35 ? .build : .breakdown) : .groove
        if debug {
            debugLine = String(format: "bass %.0f/%.0f ref %.0f def %.1f | hiT %.1f centT %.2f fluxT %.2f lvT %.1f | rise %.2f",
                               bassF, bassSlow, bassRef, deficit, hiF - hiS, centF - centS,
                               (fluxF - fluxS) / max(0.05, fluxS), lvF - lvS, rise)
        }

        // novelty: every 0.5 s compare the last 3 s with the 6 s before
        var v = [Float](repeating: 0, count: 22)
        var cs: Float = 0
        for i in 0..<12 { cs += chroma[i] }
        for i in 0..<12 { v[i] = cs > 0 ? chroma[i] / cs * 1.5 : 0 }
        var gm: Float = 0
        var g = [Float](repeating: 0, count: 8)
        for j in 0..<8 { for k in 0..<8 { g[j] += dbs[j * 8 + k] }; g[j] /= 8; gm += g[j] }
        gm /= 8
        for j in 0..<8 { v[12 + j] = (g[j] - gm) / 15 }
        v[20] = lvF / 20
        v[21] = min(deficit, 30) / 15
        for i in 0..<22 { hopAcc[i] += v[i] }
        hopN += 1
        if now - lastHop >= 0.5 {
            lastHop = now
            hops.append(hopAcc.map { $0 / Float(max(1, hopN)) })
            for i in hopAcc.indices { hopAcc[i] = 0 }
            hopN = 0
            if hops.count > 18 { hops.removeFirst(hops.count - 18) }
            if hops.count == 18 {
                var ma = [Float](repeating: 0, count: 22), mb = ma
                for h in 0..<12 { for i in 0..<22 { mb[i] += hops[h][i] / 12 } }
                for h in 12..<18 { for i in 0..<22 { ma[i] += hops[h][i] / 6 } }
                var d2: Float = 0
                for i in 0..<22 { d2 += (ma[i] - mb[i]) * (ma[i] - mb[i]) }
                let nov = d2.squareRoot()
                if novHist.count >= 30 {
                    var mean: Float = 0
                    for x in novHist { mean += x }
                    mean /= Float(novHist.count)
                    var vr: Float = 0
                    for x in novHist { vr += (x - mean) * (x - mean) }
                    let sd = max(0.02, (vr / Float(novHist.count)).squareRoot())
                    let n1 = novHist[novHist.count - 1], n2 = novHist[novHist.count - 2]
                    if n1 > n2 && n1 >= nov && n1 > mean + 2 * sd && n1 > 0.12 && now - lastBoundary > 10 {
                        lastBoundary = now
                        if event == nil { event = .boundary((n1 - mean) / sd) }
                    }
                }
                novelty = nov
                novHist.append(nov)
                if novHist.count > 120 { novHist.removeFirst() }
            }
        }
        return event
    }
}
