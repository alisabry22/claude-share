#!/bin/bash
# Builds "Claude Share.app" into ~/Applications, starts it at login,
# links the CLI into ~/.local/bin and turns on background session sync.
set -euo pipefail

REPO_DIR="$(cd "$(dirname "$0")" && pwd)"
APP_DIR="$HOME/Applications/Claude Share.app"
LOGIN_AGENT="$HOME/Library/LaunchAgents/com.claude-share.app.plist"
BUILD_DIR="$(mktemp -d)"
trap 'rm -rf "$BUILD_DIR"' EXIT

echo "Building Claude Share.app…"
swiftc -O -o "$BUILD_DIR/ClaudeShare" "$REPO_DIR/app/ClaudeShare.swift"

pkill -x ClaudeShare 2>/dev/null || true
rm -rf "$APP_DIR"
mkdir -p "$APP_DIR/Contents/MacOS" "$APP_DIR/Contents/Resources"
cp "$BUILD_DIR/ClaudeShare" "$APP_DIR/Contents/MacOS/ClaudeShare"
cp "$REPO_DIR/claude-share" "$APP_DIR/Contents/Resources/claude-share"
chmod +x "$APP_DIR/Contents/Resources/claude-share"
cat > "$APP_DIR/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>Claude Share</string>
  <key>CFBundleDisplayName</key><string>Claude Share</string>
  <key>CFBundleIdentifier</key><string>com.claude-share.app</string>
  <key>CFBundleExecutable</key><string>ClaudeShare</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>LSMinimumSystemVersion</key><string>13.0</string>
  <key>LSUIElement</key><true/>
</dict>
</plist>
PLIST
codesign --force --sign - "$APP_DIR" >/dev/null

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
launchctl bootout "gui/$(id -u)" "$LOGIN_AGENT" 2>/dev/null || true
launchctl bootstrap "gui/$(id -u)" "$LOGIN_AGENT"

echo "Turning on background session sync…"
"$HOME/.local/bin/claude-share" install

echo "Done. Look for the two-people icon in the menu bar."
