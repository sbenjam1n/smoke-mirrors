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

Chapters run 1½ to 2½ minutes (menu → Pacing), evolve slowly inside (artwork, terrain and colour plates blend over 5 to 7 seconds), and change on a kick with a 10-second crossfade. One full Journey is about 15 minutes.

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
- **Demo Beat**: a silent built-in groove, for previews.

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
| visual | journey | journey, smoke, stargate (menu: Visual) |
| pace | 1.0 | chapter length multiplier: 1.5 unhurried, 1 normal, 0.6 brisk (menu: Pacing) |

## Hacking
- Edit visuals without rebuilding: copy `Sources/Shaders.metal` to `~/Library/Application Support/SmokeMirrors/Shaders.metal`; it's loaded instead on next start.
- Offscreen render + GPU benchmark (no window, no permissions): `build/SmokeMirrors.app/Contents/MacOS/SmokeMirrors --snapshot DIR [--size 1536x960] [--silent] [--discrete]`. Add `-chapter 0..5` (smoke, star gate, cloud tank, landscapes, alignment, feedback) with `-orient 1 -tex N -plate N -jewels 1` to hold one look, or `-visual journey -pace 0.12 -seconds 200 -shots 20` to fast-forward the whole Journey
- Live preview: `.../SmokeMirrors -audioSource demo --trip --preview-seconds 20`
- Log: `~/Library/Logs/SmokeMirrors.log`
- Signing: `./make-signing-identity.sh` (one time) creates a local certificate so rebuilds keep the same identity and macOS keeps the permissions. Without it, builds are ad-hoc signed, and macOS asks again after every rebuild.
