#!/bin/sh
# Builds build/HerdrBar.app with SwiftPM (no Xcode needed).
#
# Settings (environment):
#   VERSION=0.1.0          version shown to people (CFBundleShortVersionString)
#   BUILD=4                build number; raise it when the icon changes, since
#                          Notification Center caches icons per build
#   ARCHS="arm64 x86_64"   architectures; default is this Mac's only
#   BUNDLE_HERDR_ICON=0    leave Herdr's icon out (release zips do); the app
#                          then loads it from the installed Herdr while running
#   HERDR_APP=/path        where Herdr.app is (default /Applications/Herdr.app)
#   OUT=build              folder for the app
#   REGISTER=1             register the app with Launch Services (0 for releases)
set -eu
cd "$(dirname "$0")"

VERSION="${VERSION:-0.1.0}"
BUILD="${BUILD:-4}"
ARCHS="${ARCHS:-$(uname -m)}"
BUNDLE_HERDR_ICON="${BUNDLE_HERDR_ICON:-1}"
HERDR_APP="${HERDR_APP:-/Applications/Herdr.app}"
OUT="${OUT:-build}"
REGISTER="${REGISTER:-1}"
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

# Herdr's icon is Herdr's logo, so it isn't kept in this repo or shipped in
# releases. Local builds copy it from the installed app, which also gives
# notifications an icon.
ICON_KEY=""
if [ "$BUNDLE_HERDR_ICON" = "1" ]; then
  if [ -f "$HERDR_APP/Contents/Resources/Herdr.icns" ]; then
    cp "$HERDR_APP/Contents/Resources/Herdr.icns" "$APP/Contents/Resources/AppIcon.icns"
    ICON_KEY="<key>CFBundleIconFile</key><string>AppIcon</string>"
  else
    echo "note: $HERDR_APP not found; building without Herdr's icon"
  fi
fi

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
