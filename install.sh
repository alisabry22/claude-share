#!/bin/bash
# Builds "Claude Share.app" into ~/Applications, starts it at login,
# links the CLI into ~/.local/bin and turns on background session sync.
set -euo pipefail

REPO_DIR="$(cd "$(dirname "$0")" && pwd)"
APP_DIR="$HOME/Applications/Claude Share.app"
LOGIN_AGENT="$HOME/Library/LaunchAgents/com.claude-share.app.plist"

"$REPO_DIR/build-app.sh"

pkill -f "Claude Share.app/Contents/MacOS/ClaudeShare" 2>/dev/null || true
mkdir -p "$HOME/Applications"
rm -rf "$HOME/Applications/Claude Share.app"
ditto "$REPO_DIR/build/Claude Share.app" "$APP_DIR"

echo "Linking CLI to ~/.local/bin/claude-share…"
mkdir -p "$HOME/.local/bin"
ln -sf "$APP_DIR/Contents/Resources/claude-share" "$HOME/.local/bin/claude-share"

echo "Starting at login…"
mkdir -p "$(dirname "$LOGIN_AGENT")"
cat > "$LOGIN_AGENT" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>com.claude-share.app</string>
  <key>ProgramArguments</key>
  <array><string>/usr/bin/open</string><string>-a</string><string>$APP_DIR</string></array>
  <key>RunAtLoad</key><true/>
</dict>
</plist>
PLIST

echo "Turning on background session sync…"
"$HOME/.local/bin/claude-share" install

open "$APP_DIR"
echo "Done. Look for the two-people icon in the menu bar."
