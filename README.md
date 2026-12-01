# Smoke & Mirrors

An audio-reactive screensaver for macOS 14+ (Metal, no Xcode needed) with two scenes. By default it alternates between them every 64 beats with a slow crossfade.

**Smoke & Mirrors:** kaleidoscopic smoke lit red from the centre. Mirrored spectrum rays streak out with light trails, every kick fires a polygon shockwave that matches the mirror count, and the number of mirrors changes every 16 beats. With no audio it settles into a slow smoke flower.

**Stargate:** an original take on the slit-scan finale of *2001*. Two planes of light rush toward you out of a glowing slit. Bass sets your speed through the corridor, and each kick fires a gate of light out of the slit. The planes are either many thin lanes of light, whose brightness follows the spectrum (bass in the middle, highs outside), or a false-colour landscape with contour lines that thicken with the bass. The slit turns horizontal or vertical as the music moves on.

It's a menu-bar app (✨ icon), not a `.saver` bundle, because macOS screen savers can't reliably get audio input. It watches HID idle time and takes over every screen at `.screenSaver` level. Any input dismisses it.

**Trip Mode** (menu): mouse movement doesn't exit. Tab or S switches scene, → or Space moves to the next pattern, ↑ shifts the colours, and Esc or a click exits. The display is held awake while it runs.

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
| sceneBeats | 16 | beats between pattern changes (menu: Mirror Change Every) |
| visual | alternate | alternate, smoke, stargate (menu: Visual) |
| alternateBeats | 64 | beats per scene when alternating |

## Hacking
- Edit visuals without rebuilding: copy `Sources/Shaders.metal` to `~/Library/Application Support/SmokeMirrors/Shaders.metal`; it's loaded instead on next start.
- Offscreen render + GPU benchmark (no window, no permissions): `build/SmokeMirrors.app/Contents/MacOS/SmokeMirrors --snapshot DIR [--size 1536x960] [--silent] [--discrete]`; add `-visual stargate -sgVariant 0..3` or `-visual alternate -alternateBeats 8` to pick what renders
- Live preview: `.../SmokeMirrors -audioSource demo --trip --preview-seconds 20`
- Log: `~/Library/Logs/SmokeMirrors.log`
- Signing: `./make-signing-identity.sh` (one time) creates a local certificate so rebuilds keep the same identity and macOS keeps the permissions. Without it, builds are ad-hoc signed, and macOS asks again after every rebuild.
