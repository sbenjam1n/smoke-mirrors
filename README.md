# Smoke & Mirrors

An audio-reactive screensaver for macOS 14+ (Metal, no Xcode needed: the Command Line Tools are enough). It listens to whatever the Mac is playing and turns it into kaleidoscopic smoke, slit-scan corridors, cloud tanks and more. It follows the beat, the song's builds and drops, its key and chords, and its stereo field.

The default **Grand Tour** is built around **Journey**, a long-form sequence whose order and pacing follow the construction of the Star Gate finale of *2001: A Space Odyssey*, with four more worlds woven in. The scenes are original takes on their inspirations: no footage, game assets or third-party shader code. The first scene, **Smoke & Mirrors**, is one of the chapters, and you can also pin it on its own.

| chapter | after the film | how the music drives it |
|---|---|---|
| Alignment (prelude, first pass only) | the Jupiter / moons alignment | bass lights the planet's limb; highs twinkle the stars |
| Star Gate · vertical slit | slit-scan "two seemingly infinite planes"; artwork types after the film's (op art, moiré, printed circuits, architectural drawings) plus light lanes and terrain | bass is speed, kicks fire gates of light, spectrum lights the lanes; it accelerates through the chapter |
| Cloud Tank | "coloured paints and chemicals swirling in… a cloud tank, shot in slow motion" | ink jets fed by bass / mids / highs, a fresh bloom and a star flare on each kick |
| Star Gate · horizontal slit | | |
| Jewels | the floating faceted shapes (from memory of the film) | facets flash on highs and kicks |
| Feedback | Hydra-style feedback patches: Melt, Tunnel, Chroma Flow, Bloom | see below |
| Landscapes | aerial Hebrides / Scottish mountains / Monument Valley recoloured "with different colour filters… in an optical printer" | bass dips the altitude and speeds the flight; highs light the contours |
| Smoke & Mirrors | the original: kaleidoscopic smoke, spectrum rays, polygon shockwaves (an iris of sorts) | as before |

**More worlds.** The default **Grand Tour** weaves these in between the 2001 chapters. Each can also be pinned from menu → Visual:

| mode | inspired by | what you see / how the music drives it |
|---|---|---|
| Trinity | the atomic-test montage in *Twin Peaks: The Return*, Part 8 | an endless monochrome push into a roiling cloud (log-polar zoom), embers streaming past, a vortex inside, darkness, then a golden orb. Bass drives the push and the turbulence, highs the embers |
| The Void | the abstract trip scenes of *Enter the Void* ("underwater forms of life… made of neon lights… the background black") | red neon fractal "ferns" (an iterated fold fractal) pulsing on black, then drifting bokeh city lights, then a tunnel of light. Bass pulses the organisms, mids morph them |
| Phosphenes | Klüver's form constants, via the Bressloff–Cowan retino-cortical model | cortical planforms mapped through the log-polar map become tunnels, funnels, spirals, honeycombs, checkerboards and cobwebs, morphing into one another. Surfaces "breathe" with the bass and drift; eigengrau and visual snow sit underneath |
| Rail | the mood of the rhythm-violence game *Thumper* (an original take, not the game) | a dark chrome track banking through a red void, spectrum-lit lanes, hoops, and a bar of light charging at you on every kick |

Safety: every flash is beat-locked (about 2 Hz at most) and moderate. Nothing strobes in the 3–30 Hz photosensitive range.

Chapters run 1½ to 2½ minutes (menu → Pacing), evolve slowly inside (artwork, terrain and colour plates blend over 5 to 7 seconds), and change on a kick with a 10-second crossfade. One full Journey is about 15 minutes.

**Listening** (details, research and sources in [PLAN.md](PLAN.md)):

| | what it hears | what you see |
|---|---|---|
| Song structure | breakdowns (the bass drops away), builds (risers, snare rolls, rising level), the drop (the bass slams back on a kick), and section changes in any genre (a running novelty measure of harmony and timbre) | builds pull everything inward, drain the colour and close the vignette; the drop floods the colour back with a bloom (one pulse) and turns the mirrors. Chapter changes prefer drops (fast 2½ s crossfade) and section boundaries, and wait for a build to finish. Breakdowns slow time to 70 % and lengthen the crossfade |
| Colour from harmony | the key (Krumhansl–Schmuckler on a chromagram) and the chords (triad templates) | the key sets the palette's base hue on Scriabin's circle of fifths (C red, G orange, D yellow …); chords sway it; clearly minor keys cool the shadows. Without a clear key, the colour drifts as before |
| Stereo | left and right separately: pan per band, stereo width | Smoke's rays and silver, Star Gate's walls and Rail's lanes each hear their own side; trails drift toward where the sound is; wide mixes spread the colour fringes. Mono input looks exactly as before |
| Desktop melt | | each session opens on your own desktop, which drips, swirls and dissolves into the visuals over about 9 seconds (kicks knock it apart faster). The still is taken just before the show and lives only in GPU memory; it's never saved |

Song structure, key colour and the desktop melt each have a menu switch; with them off the app behaves exactly as before.

**Feedback operators.** These ideas come from [Hydra](https://hydra.ojack.xyz) and are reimplemented in `Shaders.metal`, available to any chapter: the last frame modulates its own lookup (`modAmt`), rotates it by colour (`modRot`), zooms it by brightness (`modScale`), or pushes it along colour-channel differences (`modHue`). On top of that come a compounding hue rotation (`colorama`), posterisation and a `diff` combine.

It's a menu-bar app (✨ icon), not a `.saver` bundle, because macOS screen savers can't reliably get audio input. It watches HID idle time and takes over every screen at `.screenSaver` level. Any input dismisses it.

**Trip Mode** (menu): mouse movement doesn't exit. → or Space moves to the next chapter, ↓ evolves the pattern, Tab jumps to Smoke & Mirrors and back, ↑ shifts the colours, and Esc or a click exits. Chapter names appear as captions. The display is held awake.

## Install / remove
    ./install.sh      # build → ~/Applications, LaunchAgent (starts at login), turns the built-in saver timer off
    ./uninstall.sh    # removes everything, restores the built-in saver timer
    KEEP_SYSTEM_SAVER=1 ./install.sh   # install but leave the built-in saver timer alone

## Audio
- **System audio** (default): reacts to whatever the Mac plays, even on headphones. Needs **Screen Recording** permission (ScreenCaptureKit; only audio is used). Grant it, then use menu → Restart.
- **Microphone**: reacts to the room. Needs Microphone permission.
- **Demo Beat**: a silent built-in stereo "song" for previews: groove, breakdown, build, drop, then a new key.

## Settings (menu bar, or `defaults write com.user.smokemirrors <key> <value>`)
| key | default | |
|---|---|---|
| idleMinutes | 10 | 0 = manual only |
| audioSource | auto | auto, system, mic, demo, none |
| keepAwakeWithMusic | false | hold the display awake while music plays (delays sleep/lock while you're away) |
| renderScale | 0.5 | fraction of native pixels to render |
| maxFPS | 60 | |
| preferDiscreteGPU | false | default uses the integrated GPU |
| respectVideoPlayback | true | don't start while video holds the display awake |
| mirrorSecondaryScreens | true | |
| sceneBeats | 16 | Smoke & Mirrors: beats between mirror-count changes |
| visual | tour | tour, journey, part8, void, phosphenes, rail, smoke, stargate (menu: Visual) |
| pace | 1.0 | chapter length multiplier: 1.5 unhurried, 1 normal, 0.6 brisk (menu: Pacing) |
| followStructure | true | builds, drops and section changes steer chapters and colour |
| keyColour | true | the key and chords steer the palette |
| meltDesktop | true | open on the desktop and melt it (needs the Screen Recording permission already used for audio) |

## Hacking
- Edit visuals without rebuilding: copy `Sources/Shaders.metal` to `~/Library/Application Support/SmokeMirrors/Shaders.metal`; it's loaded instead on next start.
- Offscreen render + GPU benchmark (no window, no permissions): `build/SmokeMirrors.app/Contents/MacOS/SmokeMirrors --snapshot DIR [--size 1536x960] [--silent] [--discrete]`. Add `-chapter 0..9` (smoke, star gate, cloud tank, landscapes, alignment, feedback, trinity, void, phosphenes, rail; add `-chapterSeconds N` to compress a staged one) with `-orient 1 -tex N -plate N -jewels 1` to hold one look, or `-visual journey -pace 0.12 -seconds 200 -shots 20` to fast-forward the whole Journey
- Listening tests: snapshot runs print what was heard (`key D major`, `chord Bm`, `drop 0.92`, `section boundary 3.1σ`) next to where the demo song really is. `-follow 0`, `-keyColour 0` and `-mono 1` switch the new behaviours off for A/B comparisons, `-hue H` pins the starting colour, `-debugStructure 1` prints the detector's envelopes, and `-desktopTest 1` opens on a synthetic desktop (tests never capture the real screen)
- Live preview: `.../SmokeMirrors -audioSource demo --trip --preview-seconds 20`
- Log: `~/Library/Logs/SmokeMirrors.log`
- Signing: `./make-signing-identity.sh` (one time) creates a local certificate so rebuilds keep the same identity and macOS keeps the permissions. Without it, builds are ad-hoc signed, and macOS asks again after every rebuild.

## Sources

Research behind each part. The scenes are interpretations written from these descriptions; nothing is copied from the films, the game or Hydra's code.

**Journey: the Star Gate of *2001: A Space Odyssey***
- [2001: A Space Odyssey (Wikipedia)](https://en.wikipedia.org/wiki/2001:_A_Space_Odyssey)
- [Douglas Trumbull on creating the special effects for *2001*](https://scrapsfromtheloft.com/movies/douglas-trumbull-creating-special-effects-2001-a-space-odyssey/)
- [The Special Effects of *2001* (2001archive)](https://2001archive.org/resources/the-special-effects-of-2001-a-space-odyssey/)
- [Slit-scan photography (Wikipedia)](https://en.wikipedia.org/wiki/Slit-scan_photography)
- [SlashFilm on the slit-scan machine](https://www.slashfilm.com/680507/this-genius-invention-made-2001-a-space-odysseys-most-complex-scene-possible/)

**Feedback operators: Hydra** (AGPL; the ideas are reimplemented, not the code)
- [Hydra](https://hydra.ojack.xyz) and its [documentation](https://hydra.ojack.xyz/docs)
- [Hydra docs: modulate](https://hydra.ojack.xyz/docs/docs/learning/video-synth-basics/modulate/)
- [Hydra Book: Textures](https://hydra.ojack.xyz/docs/docs/learning/guides/textures/)
- [hydra-synth `glsl-functions.js`](https://github.com/hydra-synth/hydra-synth/blob/main/src/glsl/glsl-functions.js) (read for how each operator behaves)

**Trinity: *Twin Peaks: The Return*, Part 8**
- [Paste: The Elemental Power of Twin Peaks' Atomic Montage](https://pastemagazine.com/movies/twin-peaks/the-elemental-power-of-twin-peaks-atomic-montage)
- [BFI: *Twin Peaks: The Return* episodes 7 & 8](https://www.bfi.org.uk/sight-and-sound/video/twin-peaks-return-episodes-7-8-recap-extremes-experience)
- [Framerated on Part 8](https://www.framerated.co.uk/?p=11840)
- [The Week on the score](https://theweek.com/uk/articles/708652/lets-talk-about-crazy-score-new-twin-peaks)

**The Void: *Enter the Void***
- [Enter the Void (Wikipedia)](https://en.wikipedia.org/wiki/Enter_the_Void)
- [Den of Geek: Gaspar Noé interview](https://www.denofgeek.com/movies/gaspar-no%C3%A9-interview-enter-the-void-illegal-substances-and-life-after-death/)
- [PopMatters: Death Tripping: *Enter the Void*](https://popmatters.com/death-tripping-enter-the-void-2495442900.html)

**Phosphenes: form constants**
- Bressloff, Cowan, Golubitsky, Thomas & Wiener, [What geometric visual hallucinations tell us about the visual cortex](https://pubmed.ncbi.nlm.nih.gov/11860679/), *Neural Computation* 2002, and [Geometric visual hallucinations, Euclidean symmetry and the functional architecture of striate cortex](https://pmc.ncbi.nlm.nih.gov/articles/PMC1088430/), *Phil. Trans. R. Soc. B* 2001
- [Plus Magazine on form constants](https://plus.maths.org/comment/5210)
- [Ganzflicker vs Ganzfeld hallucinations, *Scientific Reports* 2024](https://www.ncbi.nlm.nih.gov/pmc/articles/PMC10825158/)
- [Flicker-light induced visual phenomena](https://pubmed.ncbi.nlm.nih.gov/21123084/)
- [Frontiers: psychedelic visual phenomenology](https://www.frontiersin.org/journals/psychology/articles/10.3389/fpsyg.2024.1397064/full)

**Rail: the mood of *Thumper*** (an original runner, not a recreation)
- [Game Developer: how *Thumper* uses striking visuals](https://gamedeveloper.com/design/how-i-thumper-i-uses-striking-visuals-to-complement-gameplay-at-every-turn)
- [Thumper (Wikipedia)](https://en.wikipedia.org/wiki/Thumper_(video_game))
- [GamingBolt: *Thumper* interview](https://gamingbolt.com/thumper-interview-inside-rhythmic-violence)

**Listening: song structure** (details in [PLAN.md](PLAN.md))
- Yadati, Larson, Liem & Hanjalic, [Detecting Drops in Electronic Dance Music](https://archives.ismir.net/ismir2014/paper/000297.pdf), ISMIR 2014
- [drop-detector](https://github.com/felixmeyer6/drop-detector) (context features before and after the impact)
- Solberg & Dibben, [Peak experiences with electronic dance music](https://eprints.whiterose.ac.uk/145911/1/Solberg%26Dibben2019.pdf), 2019
- [Continuous processes in EDM: snare rolls and risers](https://mtosmt.org/issues/mto.21.27.2/mto.21.27.2.smith.pdf), *Music Theory Online*
- [MusicRadar: build-ups and breakdowns](https://www.musicradar.com/how-to/build-up-break-down)
- [Foote novelty segmentation](https://audiolabs-erlangen.de/resources/MIR/FMP/C4/C4S4_NoveltySegmentation.html) (FMP notebooks)

**Listening: key and chords**
- [Understanding the algorithm behind audio key detection](https://arxiv.org/html/2505.17259v1) (FFT → chroma → Krumhansl–Schmuckler)
- [Polyphonic audio key finding using the Spiral Array CEG algorithm](https://www.academia.edu/31215235/Polyphonic_Audio_Key_Finding_Using_the_Spiral_Array_CEG_Algorithm)
- [Fujishima: real-time chord recognition with pitch class profiles](https://ccrma.stanford.edu/~jos/mus423h/Real_Time_Chord_Recognition_Musical.html) (CCRMA)
- [Chroma feature (Wikipedia)](https://en.wikipedia.org/wiki/Chroma_feature)
- [Clavier à lumières](https://en.wikipedia.org/wiki/Clavier_%C3%A0_lumi%C3%A8res) (Scriabin's colour circle)

**Listening: stereo**
- Avendano, [Frequency-domain source identification and manipulation in stereo mixes for enhancement, suppression and re-panning applications](https://www.ee.columbia.edu/~dpwe/papers/Aven03-unmix.pdf), IEEE WASPAA 2003 (the panning index)

**Desktop melt: ScreenCaptureKit and Metal**
- [SCScreenshotManager](https://developer.apple.com/documentation/screencapturekit/scscreenshotmanager.md)
- [SCContentFilter](https://developer.apple.com/documentation/screencapturekit/sccontentfilter.md) (leaving the app's own windows out)
- [Correctly sized ScreenCaptureKit screenshots](https://developer.apple.com/forums/thread/765360) (Apple Developer Forums)
- [MTKTextureLoader `.SRGB` option](https://developer.apple.com/documentation/metalkit/mtktextureloader/option/srgb.md)
