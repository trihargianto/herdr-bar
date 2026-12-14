#!/bin/sh
# Builds HerdrBar.app with SwiftPM (no Xcode needed).
set -eu
cd "$(dirname "$0")"

swift build -c release
BIN="$(swift build -c release --show-bin-path)/HerdrBar"
APP="build/HerdrBar.app"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/HerdrBar"
# Herdr's icon, taken from the installed app at build time (it is Herdr's
# logo, so it isn't kept in this repo). Without it, the app falls back to a
# system symbol in the menu bar and a blank icon on notifications.
HERDR_APP="${HERDR_APP:-/Applications/Herdr.app}"
if [ -f "$HERDR_APP/Contents/Resources/Herdr.icns" ]; then
  cp "$HERDR_APP/Contents/Resources/Herdr.icns" "$APP/Contents/Resources/AppIcon.icns"
else
  echo "note: $HERDR_APP not found; building without Herdr's icon"
fi

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>HerdrBar</string>
    <key>CFBundleDisplayName</key><string>Herdr Bar</string>
    <key>CFBundleIdentifier</key><string>local.herdrbar.app</string>
    <key>CFBundleExecutable</key><string>HerdrBar</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>0.2.0</string>
    <key>CFBundleVersion</key><string>3</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <key>LSUIElement</key><true/>
</dict>
</plist>
PLIST

codesign --force --sign - "$APP"
# Make Launch Services (and Notification Center) pick up the icon now.
touch "$APP"
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$APP" || true
echo "Built $APP"
