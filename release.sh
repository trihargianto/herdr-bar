#!/bin/sh
# Builds a universal release zip and publishes it as a GitHub release.
#
#   ./release.sh 0.1.0           build dist/HerdrBar-0.1.0.zip and publish v0.1.0
#   ./release.sh 0.1.0 --draft   same, as a draft release
#   ./release.sh 0.1.0 --local   build the zip only
#
# The zip uses Herdr Bar's own icon, not Herdr's (see build.sh), and is signed ad hoc, not
# notarized, so macOS asks people to allow it once (see the release notes).
set -eu
cd "$(dirname "$0")"

VERSION="${1:?usage: ./release.sh <version> [--draft|--local]}"
MODE="${2:-}"
TAG="v$VERSION"
ZIP="dist/HerdrBar-$VERSION.zip"

if [ "$MODE" != "--local" ] && [ -n "$(git status --porcelain)" ]; then
  echo "error: commit your changes first; the release is built from HEAD" >&2
  exit 1
fi

# Built apart from build/ so the app you run locally stays as it is.
# Build number from the clock: always higher than any earlier build, so
# Notification Center refreshes its cached icon.
VERSION="$VERSION" BUILD="$(date -u +%Y%m%d%H%M)" ARCHS="arm64 x86_64" \
  BUNDLE_HERDR_ICON=0 OUT=dist/stage REGISTER=0 UPDATES=1 ./build.sh

mkdir -p dist
rm -f "$ZIP"
# ditto keeps the bundle's signature and attributes intact.
ditto -c -k --keepParent dist/stage/HerdrBar.app "$ZIP"
# The app installs an update only with a valid signature from this key.
swift scripts/update-key.swift sign "$ZIP"
SHA="$(shasum -a 256 "$ZIP" | cut -d' ' -f1)"
echo "Zipped $ZIP"
echo "sha256 $SHA"

[ "$MODE" = "--local" ] && exit 0

NOTES="$(mktemp)"
cat > "$NOTES" <<EOF
## Install

1. Download **HerdrBar-$VERSION.zip** below and unzip it.
2. Move **HerdrBar.app** to your Applications folder.
3. Open it. macOS will block it the first time, because the app is not notarized by Apple.
   Open **System Settings > Privacy & Security**, scroll down, and click **Open Anyway** next to HerdrBar. You only do this once.

   Or, in Terminal:
   \`\`\`sh
   xattr -dr com.apple.quarantine /Applications/HerdrBar.app
   \`\`\`
4. Look for the ram in your menu bar.

Already have Herdr Bar 0.2.0 or later? It updates itself.

Requires macOS 14 or later and Herdr with herdr-core. Runs on Apple Silicon and Intel.

The menu bar shows the Herdr ram, taken from your installed Herdr. The app itself uses Herdr Bar's own icon, since the download doesn't include Herdr's logo.

sha256: \`$SHA\`
EOF

FLAGS=""
[ "$MODE" = "--draft" ] && FLAGS="--draft"
# shellcheck disable=SC2086
gh release create "$TAG" "$ZIP" "$ZIP.sig" --title "Herdr Bar $VERSION" --notes-file "$NOTES" --target "$(git rev-parse HEAD)" $FLAGS
rm -f "$NOTES"
