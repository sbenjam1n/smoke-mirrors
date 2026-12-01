# Smoke & Mirrors

An audio-reactive cellular-automata screensaver for macOS 14+ (Metal, no Xcode needed). It's a jukebox of automata that morph into each other in time with the music:

| family | presets |
|---|---|
| Cyclic CA | 313, Perfect Spirals, Cyclic Spirals, Turbulent Phase, Demons, Stripes, Maps |
| Life-like / Generations | Life, HighLife, Day & Night, Diamoeba, Anneal, Coral, Maze, Brian's Brain, Star Wars, Frogs, Spirals, Fireworks, Bloomerang, Belzhab, Lava, Sticks |
| Gray-Scott reaction-diffusion | Coral, Mitosis, Labyrinth, Worms, Holes, Moving Spots |
| Elementary 1D | rules 30, 45, 73, 90, 105, 110, 122, 126, 150, 18, 57, 62, 129, 137, 146, 161, 182, 193, 225 |

Each scene picks a layout (flat, kaleidoscope with 4–12 mirrors, or a polar tunnel / waterfall for 1D rules) and a palette.

**How the music drives it:** kicks drop splats into the grid and make time leap ahead. Bass sets the simulation speed. A ring around the centre turns the live spectrum into cells, and in 1D rules the spectrum flips bits in the newest row. Every 16 beats the rule mutates on the live grid; every *scene length* (32 beats by default) it morphs to another family.

**Morphs:** the incoming automaton is seeded from the picture on screen, so the new rules start out as the old image and eat it. Both run at once through one of eight transitions: Pixel Dissolve, Iris, Shards, Spiral, Luma Burn, Vortex, Melt, Glitch. Transitions last 8 beats.

It's a menu-bar app (✨ icon), not a `.saver` bundle, because macOS screen savers can't reliably get audio input. It watches HID idle time and takes over every screen at `.screenSaver` level. Any input dismisses it.

**Trip Mode** (menu): mouse movement doesn't exit. → or Space morphs to the next scene, ↑ mutates the rule, Esc or a click exits. The display is held awake while it runs.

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
| sceneBeats | 32 | beats per automaton before morphing (menu: Scene Length) |

## Hacking
- Edit visuals without rebuilding: copy `Sources/Shaders.metal` to `~/Library/Application Support/SmokeMirrors/Shaders.metal`; it's loaded instead on next start.
- Offscreen tests (no window, no permissions), run from `build/SmokeMirrors.app/Contents/MacOS/SmokeMirrors`:
  - `--snapshot DIR`: one frame per family plus GPU timings (`contact.png`)
  - `--transitions DIR`: every transition effect mid-morph (`transitions.png`)
  - `--director DIR`: a 96 s auto-directed session (`director.png`)
- Live preview: `.../SmokeMirrors -audioSource demo -sceneBeats 8 --trip --preview-seconds 20`
- Log: `~/Library/Logs/SmokeMirrors.log`
- Rebuilding changes the ad-hoc code signature, so macOS may ask for the permissions again.
