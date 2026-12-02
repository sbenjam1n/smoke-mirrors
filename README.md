# Smoke & Mirrors

An audio-reactive screensaver for macOS 14+ (Metal, no Xcode needed). By default it plays **Journey**, a long-form sequence whose order and pacing follow the construction of the Star Gate finale of *2001: A Space Odyssey*. The scenes are original takes on that structure, not footage. Your original **Smoke & Mirrors** scene is one of its chapters, and you can also pin it on its own.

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

All three behaviours can be switched off in the menu; with them off the app behaves exactly as before.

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
