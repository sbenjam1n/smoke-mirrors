#!/bin/bash
# Build, install to ~/Applications, start at login via a LaunchAgent, and hand it the screen-saver slot.
#   KEEP_SYSTEM_SAVER=1 ./install.sh   leaves the built-in macOS screen saver timer alone
set -euo pipefail
cd "$(dirname "$0")"
LABEL=com.user.smokemirrors
DEST="$HOME/Applications/SmokeMirrors.app"
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
SUPPORT="$HOME/Library/Application Support/SmokeMirrors"
DOMAIN="gui/$(id -u)"

./build.sh
launchctl bootout "$DOMAIN/$LABEL" 2>/dev/null || true
mkdir -p "$HOME/Applications" "$SUPPORT" "$HOME/Library/LaunchAgents"
rm -rf "$DEST"
cp -R build/SmokeMirrors.app "$DEST"

cat > "$PLIST" <<PL
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>$LABEL</string>
  <key>ProgramArguments</key><array><string>$DEST/Contents/MacOS/SmokeMirrors</string></array>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><dict><key>SuccessfulExit</key><false/></dict>
  <key>ProcessType</key><string>Interactive</string>
  <key>LimitLoadToSessionType</key><string>Aqua</string>
  <key>StandardOutPath</key><string>$HOME/Library/Logs/SmokeMirrors.log</string>
  <key>StandardErrorPath</key><string>$HOME/Library/Logs/SmokeMirrors.log</string>
</dict>
</plist>
PL

if [ "${KEEP_SYSTEM_SAVER:-0}" != 1 ]; then
  if [ ! -f "$SUPPORT/system-saver-idleTime.backup" ]; then
    defaults -currentHost read com.apple.screensaver idleTime 2>/dev/null > "$SUPPORT/system-saver-idleTime.backup" || echo 600 > "$SUPPORT/system-saver-idleTime.backup"
  fi
  defaults -currentHost write com.apple.screensaver idleTime -int 0
  echo "built-in screen saver timer off (was $(cat "$SUPPORT/system-saver-idleTime.backup")s; uninstall.sh restores it)"
fi

launchctl bootstrap "$DOMAIN" "$PLIST"
echo "installed $DEST and started $LABEL"
