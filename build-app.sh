#!/bin/bash
# Builds a universal (Apple Silicon + Intel) "Claude Share.app" and a zip of it into ./build.
set -euo pipefail

REPO_DIR="$(cd "$(dirname "$0")" && pwd)"
APP_NAME="Claude Share"
EXECUTABLE="ClaudeShare"
BUNDLE_ID="com.claude-share.app"
SCRIPT="claude-share"
VERSION="${VERSION:-$(git -C "$REPO_DIR" describe --tags --abbrev=0 2>/dev/null | sed 's/^v//' || true)}"
VERSION="${VERSION:-1.0.0}"

BUILD_DIR="${REPO_DIR:?}/build"
APP_DIR="$BUILD_DIR/$APP_NAME.app"
rm -rf "${REPO_DIR:?}/build"
mkdir -p "$APP_DIR/Contents/MacOS" "$APP_DIR/Contents/Resources"

for arch in arm64 x86_64; do
  swiftc -O -target "$arch-apple-macos13" -o "$BUILD_DIR/$EXECUTABLE-$arch" "$REPO_DIR"/app/*.swift
done
lipo -create -output "$APP_DIR/Contents/MacOS/$EXECUTABLE" "$BUILD_DIR/$EXECUTABLE-arm64" "$BUILD_DIR/$EXECUTABLE-x86_64"
rm "$BUILD_DIR/$EXECUTABLE-arm64" "$BUILD_DIR/$EXECUTABLE-x86_64"

cp "$REPO_DIR/$SCRIPT" "$APP_DIR/Contents/Resources/$SCRIPT"
chmod +x "$APP_DIR/Contents/Resources/$SCRIPT"
cat > "$APP_DIR/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>$APP_NAME</string>
  <key>CFBundleDisplayName</key><string>$APP_NAME</string>
  <key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
  <key>CFBundleExecutable</key><string>$EXECUTABLE</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$VERSION</string>
  <key>LSMinimumSystemVersion</key><string>13.0</string>
  <key>LSUIElement</key><true/>
</dict>
</plist>
PLIST
codesign --force --sign - "$APP_DIR" >/dev/null

ZIP_NAME="$(echo "$APP_NAME" | tr ' ' '-')-$VERSION.zip"
ditto -c -k --keepParent "$APP_DIR" "$BUILD_DIR/$ZIP_NAME"
echo "Built $APP_DIR ($VERSION) and build/$ZIP_NAME"
