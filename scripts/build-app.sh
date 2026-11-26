#!/usr/bin/env bash
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DIST_DIR="$REPO_ROOT/dist"
APP_BUNDLE="$DIST_DIR/S8.app"
CONTENTS="$APP_BUNDLE/Contents"
MACOS_DIR="$CONTENTS/MacOS"
RESOURCES_DIR="$CONTENTS/Resources"

echo "Building release binaries (csub + S8)..."
cd "$REPO_ROOT"
swift build -c release --product csub
swift build -c release --product S8

BIN_DIR="$(swift build -c release --show-bin-path)"

echo "Assembling $APP_BUNDLE..."
rm -rf "$APP_BUNDLE"
mkdir -p "$MACOS_DIR" "$RESOURCES_DIR"

cp "$BIN_DIR/S8" "$MACOS_DIR/S8"
cp "$BIN_DIR/csub" "$MACOS_DIR/csub"
chmod 755 "$MACOS_DIR/S8" "$MACOS_DIR/csub"

# The icon is an Icon Composer file (Liquid Glass layers). actool ships with Xcode, not with the
# Command Line Tools alone; without it the app still builds, with the generic icon.
if xcrun --find actool >/dev/null 2>&1; then
  echo "Compiling the app icon..."
  xcrun actool "$REPO_ROOT/Resources/AppIcon.icon" \
    --compile "$RESOURCES_DIR" \
    --platform macosx \
    --minimum-deployment-target 26.0 \
    --app-icon AppIcon \
    --output-partial-info-plist "$DIST_DIR/AppIcon-partial.plist" \
    --errors --warnings >/dev/null
  rm -f "$DIST_DIR/AppIcon-partial.plist"
else
  echo "warning: actool not found (it comes with Xcode 26); building S8.app without its icon." >&2
fi

# The bundle id keeps the app's old name (CSubBar): macOS ties notification, Terminal and login
# item permissions to it, and nobody sees it.
cat > "$CONTENTS/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleDisplayName</key>
    <string>S8</string>
    <key>CFBundleExecutable</key>
    <string>S8</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIconName</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>com.csub.CSubBar</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>S8</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>0.1.0</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>LSMinimumSystemVersion</key>
    <string>26.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSPrincipalClass</key>
    <string>NSApplication</string>
</dict>
</plist>
PLIST

echo "Ad-hoc signing $APP_BUNDLE..."
codesign --force --deep --sign - "$APP_BUNDLE"

echo "Done:"
echo "  CLI : $BIN_DIR/csub"
echo "  App : $APP_BUNDLE"
