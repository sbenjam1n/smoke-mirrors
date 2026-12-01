#!/bin/bash
# Stop and remove Smoke & Mirrors and restore the built-in screen saver timer.
set -uo pipefail
LABEL=com.user.smokemirrors
SUPPORT="$HOME/Library/Application Support/SmokeMirrors"
launchctl bootout "gui/$(id -u)/$LABEL" 2>/dev/null
rm -f "$HOME/Library/LaunchAgents/$LABEL.plist"
rm -rf "$HOME/Applications/SmokeMirrors.app"
if [ -f "$SUPPORT/system-saver-idleTime.backup" ]; then
  defaults -currentHost write com.apple.screensaver idleTime -int "$(cat "$SUPPORT/system-saver-idleTime.backup")"
  rm -f "$SUPPORT/system-saver-idleTime.backup"
  echo "restored built-in screen saver timer"
fi
echo "removed (settings remain in: defaults read $LABEL; delete with: defaults delete $LABEL)"
