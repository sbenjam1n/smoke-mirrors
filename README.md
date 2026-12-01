# Smoke & Mirrors

An audio-reactive screensaver for macOS 14+ (Metal, no Xcode needed). A glossy maraschino cherry sits in a kaleidoscope of smoke. Mirrored spectrum rays streak out of it, the mirror polygon fires a shockwave on every kick, and the scene changes every 16 beats. With no audio it settles into a slow smoke kaleidoscope.

It's a menu-bar app (✨ icon), not a `.saver` bundle, because macOS screen savers can't reliably get audio input. It watches HID idle time and takes over every screen at `.screenSaver` level. Any input dismisses it.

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

## Hacking
- Edit visuals without rebuilding: copy `Sources/Shaders.metal` to `~/Library/Application Support/SmokeMirrors/Shaders.metal`; it's loaded instead on next start.
- Offscreen render + GPU benchmark: `build/SmokeMirrors.app/Contents/MacOS/SmokeMirrors --snapshot /tmp/snaps [--size 1536x960] [--silent] [--discrete]`
- Live preview: `.../SmokeMirrors -audioSource demo --preview-seconds 10`
- Log: `~/Library/Logs/SmokeMirrors.log`
- Rebuilding changes the ad-hoc code signature, so macOS may ask for the permissions again.
