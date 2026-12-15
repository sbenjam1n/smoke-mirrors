# Smoke & Mirrors: listening better

There are four additions, each layered on the current look. No mode is replaced. Every new behaviour
falls back to exactly today's behaviour when the music gives nothing to follow: mono input, no tonal
centre, or no detectable sections.

| # | Idea | What you see |
|---|------|--------------|
| 1 | Song structure | Builds draw the picture inward and drain the colour. The drop releases it, and chapter changes prefer to land on drops and section boundaries. Breakdowns slow time. |
| 2 | Desktop melt | The saver opens on your own desktop, which then drips, swirls and dissolves into the visuals over about 9 s. |
| 3 | Colour from harmony | The song's key sets the palette's base hue (circle of fifths). Chord changes sway it. Minor keys sit a little cooler. |
| 4 | Stereo | Left and right are analysed separately. Spectrum rays, Star Gate walls and Rail lanes each hear their own side, trails drift toward where the sound is, and wide mixes spread the chromatic fringes. |

## Research notes

### 1. Song structure: builds, drops, sections

**What a build sounds like.** EDM's "break routine" is breakdown, then build-up, then drop
(Solberg & Dibben 2019). The building blocks are consistent across subgenres:
- The bass is removed, so its return is felt.
- Rising pitch: risers and uplifters, often filtered noise sweeping up.
- An accelerating snare roll, a "discrete acceleration".
- Rising level and brightness.

The drop is a sudden change of rhythm or bass line, preceded by a build-up and break (MusicRadar,
EDMProd, MTO).

**Drop detection in the literature.** Yadati et al. (ISMIR 2014) segment the track and then classify
the boundaries as drop or not. Later work (the open-source drop-detector) uses features that compare
the audio after the impact with the build-up before it. Both are offline. We need a causal version, so
we use the same cues as running envelopes:
- **Bass drop.** A fast bass dB envelope against a long-memory reference of "full bass" (peak follower,
  τ≈45 s release). A deficit of more than 9 dB means a breakdown. These are absolute dB values taken
  before the visual auto-gain, which would otherwise "recover" the bass during a long breakdown.
- **Rise.** The high-band dB trend (fast EMA 1 s minus slow EMA 6 s) catches risers. The
  spectral-centroid trend helps too.
- **Snare roll.** The trend of positive spectral flux in mid and high bands (fast 1.5 s minus slow 8 s).
- **Level trend.** RMS dB, fast minus slow.

**Tension** T∈[0,1] integrates the rise evidence while the bass is reduced, and decays otherwise. A
**drop** fires when the bass returns to within 5 dB of its reference, on a kick, after at least 4 s of
reduced bass. Its strength is 0.4 + 0.6·T.

**Generic section changes** (not only EDM) use Foote's novelty idea: a checkerboard kernel along the
diagonal of a self-similarity matrix. Only the band near the diagonal matters. We use a causal half of
it: every 0.5 s, compare the mean feature vector of the last 3 s against the 6 s before, using cosine
distance. The feature vector is 12-d chroma, an 8-d timbre shape and level. A peak above an adaptive
threshold (mean + 2σ over 60 s, at least 10 s apart) counts as a **boundary**. This lags the real
boundary by about 1.5–3 s, which is fine for a soft director.

**New song.** More than 1 s of silence followed by music.

**Director rules.** `due` is the chapter's length × pace.
- On a **drop**, after ≥0.5·due: change chapter with a fast 2.5 s crossfade, plus a release pulse.
  Without a chapter change, the drop still releases tension and turns the smoke's mirrors.
- On a **boundary**, after ≥0.75·due: change with the normal crossfade.
- On a **new song**, after ≥0.4·due: change.
- Fallback at 1.25·due: today's rule (next kick, or silence). It's held off while T>0.35 (a build is
  under way), up to 1.7·due.
- In a breakdown (`calm`), crossfades stretch to 16 s × pace and shader time runs at 70%. In a build,
  time runs up to 115%. Time is integrated, never jumps.

**Visual mapping**, global and subtle so every mode keeps its own character:
- Tension pulls the feedback inward a little faster, drains saturation (up to −45%) and tightens the
  vignette into tunnel vision.
- **Release** (a single pulse, τ≈1.2 s) floods the saturation back (+35%), opens the vignette and
  surges the bloom.
- **Photosensitivity:** one pulse per drop, drops at least 10 s apart, moderate. This stays out of the
  3–30 Hz range, consistent with everything else.

### 2. Desktop melt

- `SCScreenshotManager.captureImage(contentFilter:configuration:)` (macOS 14+) returns one CGImage. The
  filter is `SCContentFilter(display:excludingApplications:exceptingWindows:)` with our own app
  excluded. Apple recommends excluding the capturing app to avoid feedback. The image size is exactly
  the configuration's width and height, so we ask for the drawable size (backing × renderScale).
- It uses the **Screen Recording permission we already hold** for system audio. No new prompt. If the
  permission is missing or the capture fails or takes longer than 1.2 s, we fall back to today's
  fade-in from black.
- CGImage → MTLTexture uses `MTKTextureLoader` with `.SRGB: false`. With the default, a system sRGB
  image gets decoded twice and comes out dark. The texture therefore holds display-encoded values and
  is mixed after our own gamma step.
- **Privacy:** the image lives only in GPU memory for the first seconds of the session and is released
  on hide. It is never written to disk. Snapshot tests use a synthetic desktop drawn in code, never a
  real capture.
- Capture happens before our windows exist, so nothing of ours is in it. If the user moves or types
  during the ≈0.3 s capture of an idle start, the start is abandoned.

**The melt**, with progress m going 0→1 over about 9 s; kicks knock it forward:
- Hold still for 0.5 s.
- Columns drip downward at noise-varied speeds, and bright pixels drip faster.
- It swirls gently about the centre, with a growing chromatic split.
- Colours are pulled toward the scene underneath.
- The desktop's linear colour is also injected into the feedback buffer while m<1, so each chapter's
  own warps (zoom, curl, modulate) smear the desktop's colours into its trails.

### 3. Colour from harmony

- **Chroma.** A dedicated 8192-point FFT (5.9 Hz bins at 48 kHz) runs about 10×/s on the mid signal.
  Bins from 100 to 4200 Hz are mapped to pitch classes:
  - Tuning-tolerant triangular weight on the fractional semitone.
  - Peak emphasis: magnitude minus 1.2 × the local mean over ±8 bins, which suppresses drums.
  - Log compression.
  - The 2048-point visual FFT is too coarse below about 500 Hz for this.
- **Key.** This is the Krumhansl–Schmuckler method: Pearson correlation of a slow chroma (τ≈10 s)
  against the 24 rotated Krumhansl–Kessler profiles. It's known to need a few seconds to settle,
  hence the slow average.
  - A new key must win for 4 s before we switch.
  - Confidence is smoothstep(0.35, 0.75, r_best). Drum-only or noisy material gives low confidence,
    and the hue drifts freely as today.
- **Chord.** Fujishima's pitch-class-profile template matching: cosine of a fast chroma (τ≈0.6 s)
  against the 24 binary major and minor triads, held for at least 0.5 s.
- **Mapping.** Scriabin's colour circle follows the circle of fifths: C red, G orange, D yellow, and so
  on. His synaesthesia is disputed, and the system was likely constructed after Newton's spectrum,
  which is exactly why it's a good mapping: neighbouring keys get neighbouring colours. Our
  `sgPal(t)` is red at t=0 and turns orange then yellow as t *decreases*. So:
  - keyHue = −fifths(relMajor(key))/12. A minor shares C major's hue, since they share notes.
  - u.minor (0..1) cools the shadows slightly in the grade.
  - Chord sway: 0.03 × the chord root's signed distance from the key in fifths, clamped to ±0.09.
    I–IV–V–vi sways gently, and a far chord swings further.
- **Hue integration** keeps it continuous. With w = smoothed confidence (max 0.85):
  `hue += (1−w)·freeDrift·dt + w·angleDiff(target, hue)·(1−e^(−dt/6s))`. Here target is
  key + chord + user shift (Trip ↑) + a slow ±0.04 wobble. Chapters keep their own `hueOff`, so the
  key rotates the whole palette coherently rather than fixing each chapter to one colour. Smoke only
  uses hue for its accent (hot pink ↔ amber), so the loved look shifts only subtly.

### 4. Stereo

- The ring stores L and R. Mono sources (mic, demo, mono files) give L=R, so side is 0 and the result
  is identical to today. The existing analysis keeps using mid = (L+R)/2, which is what it averaged
  before.
- One extra 2048-point FFT on the side signal (L−R)/2. With X_L = X_M + X_S and X_R = X_M − X_S:
  - Per band, the **pan** is (E_R − E_L)/(E_R + E_L) ∈ [−1, 1]. This is the inter-channel level
    difference that a pan-pot creates. Avendano's panning index is the per-bin refinement of
    the same idea.
  - Per band, **width** is E_S/(E_M + E_S). Wide pads and reverb read as wide, and centred kick and
    vocal as narrow.
  - Pan and width are summarised for bass, mid and high.
- The spectrum buffer grows to 128 floats: [0..63] bands as now, [64..127] per-band pan.
  `vL = v·min(1, 1−pan)` and `vR = v·min(1, 1+pan)`, so a centred sound gives exactly v on both sides.
- **Where it shows:**
  - Smoke spectrum rays on the left half of the screen use the left channel, and on the right half the
    right channel, blended across the middle.
  - Each Star Gate wall uses the channel on its side of the screen.
  - Rail lanes use the channel on their side of the track.
  - Feedback trails drift slightly toward the mid-band pan, like wind.
  - Stereo width adds to the chromatic aberration.

## Implementation steps

1. **Demo song** (test harness first). DemoSynth becomes stereo, with structure, keys and chords:
   - 160-beat cycle: groove 64, breakdown 32 (no kick or bass), build 32 (snare roll doubling every
     8 beats, noise riser, pitch sweep), drop 64.
   - The key changes each cycle (A minor → D major → E minor → C major → G major).
   - Chords: i–VI–III–VII in minor, I–V–vi–IV in major.
   - Panning: hats right, ping-pong arp, a wide detuned pad.
2. **Stereo ring and analysis.** `SampleRing` holds L and R. `Analyzer` adds the side FFT, per-band
   pan, and pan and width per register, and exposes absolute dB values for the structure detector.
3. **`Listen.swift`.** `Harmony` (chroma, key, chord, hue target) and `Structure` (envelopes, tension,
   calm, drop, boundary, new song).
4. **Uniforms.** `U` gains `tension, release, calm, width, panB, panM, panH, minor, melt, keyConf`, plus
   padding. The spectrum buffer grows to 128.
5. **Conductor.** Hue integration, the director rules, time warping, release handling, and
   `beginTransition(dur:)`.
6. **Shaders.** Stereo rays, walls and lanes. Pan drift and width in fscene/fpost.
   Tension, release and calm in fscene/fpost. Minor cool in the grade. Melt in fscene and fpost.
7. **Desktop grab.** A `DesktopGrab` helper; `Saver.show` becomes capture-then-present.
   `Renderer.desktop`.
8. **Settings and menu.** New toggles:
   - `followStructure`: "Follow Song Structure (builds & drops)"
   - `keyColour`: "Colour Follows the Music's Key"
   - `meltDesktop`: "Start by Melting the Desktop"
   All default on. Stereo needs no switch.
9. **Snapshot harness.** Prints structure, key and chord events. `-desktopTest 1` uses a synthetic
   desktop.
10. **Verify, then ship.** Contact sheets of a build→drop, key-change hue shifts, stereo asymmetry and
    the melt sequence. Timings. Then README, install and commit.

## Test plan

- The demo song through `--snapshot` (pace 1). Expected log:
  - A breakdown about 31 s into each cycle.
  - Tension rising through the build.
  - A drop about 62 s in.
  - A key change each cycle.
  - Chord changes every bar.
- Mono and silence give the same visuals and timings as before: side=0, confidence≈0.
- Melt contact sheet at t = 0, 1, 3, 5, 8, 10 s over the synthetic desktop, for the tour (Alignment
  first) and for smoke.
- GPU time must stay within about 1 ms of today's per chapter. CPU analysis stays under 0.3 ms per frame.

## Risks

- **False drops in non-EDM music.** Gated on at least 4 s of 9 dB bass deficit plus a kick on return.
  Worst case is an early chapter change, never a strobe.
- **Key confidence wanders on dense mixes.** Hysteresis and confidence-weighted pull, with free drift
  as the fallback.
- **Screen capture latency on multi-display setups.** 1.2 s timeout, then a plain start.

## Sources

- Yadati et al., *Detecting Drops in Electronic Dance Music*, ISMIR 2014. https://archives.ismir.net/ismir2014/paper/000297.pdf
- drop-detector (context features, before and after the impact). https://github.com/felixmeyer6/drop-detector
- Solberg & Dibben 2019, peak experiences in EDM break routines. https://eprints.whiterose.ac.uk/145911/1/Solberg%26Dibben2019.pdf
- Continuous processes in EDM (snare rolls, risers), MTO. https://mtosmt.org/issues/mto.21.27.2/mto.21.27.2.smith.pdf
- MusicRadar on build-ups and breakdowns. https://www.musicradar.com/how-to/build-up-break-down
- Foote novelty, FMP notebook. https://audiolabs-erlangen.de/resources/MIR/FMP/C4/C4S4_NoveltySegmentation.html
- SCScreenshotManager. https://developer.apple.com/documentation/screencapturekit/scscreenshotmanager.md
- Correctly sized screenshots with ScreenCaptureKit. https://developer.apple.com/forums/thread/765360
- SCContentFilter exclusions. https://developer.apple.com/documentation/screencapturekit/sccontentfilter.md
- MTKTextureLoader `.SRGB`. https://developer.apple.com/documentation/metalkit/mtktextureloader/option/srgb.md
- Key detection walkthrough (FFT → chroma → K-S). https://arxiv.org/html/2505.17259v1
- Spiral Array CEG vs K-S in the first seconds. https://www.academia.edu/31215235/Polyphonic_Audio_Key_Finding_Using_the_Spiral_Array_CEG_Algorithm
- Fujishima PCP chord recognition. https://ccrma.stanford.edu/~jos/mus423h/Real_Time_Chord_Recognition_Musical.html
- Chroma features. https://en.wikipedia.org/wiki/Chroma_feature
- Clavier à lumières, Scriabin's colour circle. https://en.wikipedia.org/wiki/Clavier_%C3%A0_lumi%C3%A8res
- Avendano, *Frequency-domain source identification and manipulation in stereo mixes*, WASPAA 2003 (the panning index). https://www.ee.columbia.edu/~dpwe/papers/Aven03-unmix.pdf

## Status (2026-12-01): all four built, installed, commit 21757fa

Measured with the demo song (5 cycles, 5 keys) through `--snapshot`:
- **Drops** were found within 0.15 s of the real drop in every cycle, with no false drops. The build's
  snare roll originally faked one. Fixed by requiring a sudden jump (fast vs 2 s bass envelope) and by
  capping how fast the full-bass reference forgets.
- **Section boundaries** were found 2.5–4 s after each breakdown, build and drop.
- In the Grand Tour, every chapter change after the first landed on a drop.
- **Tension** went 0 → 0.84 through the build. **Calm** went to 0.99 in the breakdown. Release was a single
  pulse.
- **Keys** settled 2–9 s after each change. Minor keys report as their relative major (same notes,
  same hue), so the "minor cools the shadows" cue only fires for clearly minor material. Chords
  tracked every bar with about 1 s of lag.
- **Stereo** pan per band read +0.78 for the right-panned hats; per-band pans and width behave as expected.
  The visual effect is subtle when, as here, only light material is panned.
- **Desktop melt** checked on a synthetic desktop, and live once (the real capture opened on the screen).
- **Cost:** CPU about 0.03 ms per frame for all analysis. GPU about +0.4 ms per frame at 1536×960 versus the
  previous build on the same machine.
