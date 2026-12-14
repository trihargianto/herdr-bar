#!/bin/sh
# Builds build/HerdrBar.app with SwiftPM (no Xcode needed).
#
# Settings (environment):
#   VERSION=0.1.0          version shown to people (CFBundleShortVersionString)
#   BUILD=4                build number; raise it when the icon changes, since
#                          Notification Center caches icons per build
#   ARCHS="arm64 x86_64"   architectures; default is this Mac's only
#   BUNDLE_HERDR_ICON=0    use Herdr Bar's own icon instead of Herdr's (release
#                          zips do); the menu bar still takes the ram from the
#                          installed Herdr while running
#   HERDR_APP=/path        where Herdr.app is (default /Applications/Herdr.app)
#   OUT=build              folder for the app
#   REGISTER=1             register the app with Launch Services (0 for releases)
#   UPDATES=1              let the app update itself from GitHub Releases
#                          (release builds only; off for local builds)
set -eu
cd "$(dirname "$0")"

VERSION="${VERSION:-0.1.0}"
BUILD="${BUILD:-4}"
ARCHS="${ARCHS:-$(uname -m)}"
BUNDLE_HERDR_ICON="${BUNDLE_HERDR_ICON:-1}"
HERDR_APP="${HERDR_APP:-/Applications/Herdr.app}"
OUT="${OUT:-build}"
REGISTER="${REGISTER:-1}"
UPDATES="${UPDATES:-0}"
APP="$OUT/HerdrBar.app"

# One binary per architecture, then one universal binary.
BINS=""
for arch in $ARCHS; do
  swift build -c release --arch "$arch"
  BINS="$BINS $(swift build -c release --arch "$arch" --show-bin-path)/HerdrBar"
done

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
# shellcheck disable=SC2086
lipo -create $BINS -output "$APP/Contents/MacOS/HerdrBar"

# App icon. Local builds use Herdr's icon, copied from the installed app
# (it's Herdr's logo, so it isn't kept in this repo or shipped in releases).
# Releases, or builds without Herdr installed, use Herdr Bar's own icon
# (Resources/HerdrBar.icns, drawn by scripts/make-icon.swift).
# The menu bar ram comes from AppIcon.icns or the installed Herdr, never
# from HerdrBar.icns.
ICON_NAME="HerdrBar"
if [ "$BUNDLE_HERDR_ICON" = "1" ] && [ -f "$HERDR_APP/Contents/Resources/Herdr.icns" ]; then
  cp "$HERDR_APP/Contents/Resources/Herdr.icns" "$APP/Contents/Resources/AppIcon.icns"
  ICON_NAME="AppIcon"
else
  [ "$BUNDLE_HERDR_ICON" = "1" ] && echo "note: $HERDR_APP not found; using Herdr Bar's own icon"
  cp Resources/HerdrBar.icns "$APP/Contents/Resources/HerdrBar.icns"
fi
ICON_KEY="<key>CFBundleIconFile</key><string>$ICON_NAME</string>"
UPDATES_KEY=""
[ "$UPDATES" = "1" ] && UPDATES_KEY="<key>HBUpdates</key><true/>"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>HerdrBar</string>
    <key>CFBundleDisplayName</key><string>Herdr Bar</string>
    <key>CFBundleIdentifier</key><string>local.herdrbar.app</string>
    <key>CFBundleExecutable</key><string>HerdrBar</string>
    $ICON_KEY
    $UPDATES_KEY
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>$VERSION</string>
    <key>CFBundleVersion</key><string>$BUILD</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <key>LSUIElement</key><true/>
</dict>
</plist>
PLIST

codesign --force --sign - "$APP"
# Make Launch Services (and Notification Center) pick up the icon now.
if [ "$REGISTER" = "1" ]; then
  touch "$APP"
  /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$APP" || true
fi
echo "Built $APP ($VERSION, $ARCHS)"
