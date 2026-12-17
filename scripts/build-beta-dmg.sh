#!/bin/bash
set -euo pipefail

# Private beta, not a notarized public release. Never reads .env files,
# the login Keychain, provisioning profiles, or a developer certificate.
PROJECT_DIR=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
export DEVELOPER_DIR=${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}
BUILD_NUMBER=${BIBBLES_BETA_BUILD:-5}
BUILD_JOBS=${BIBBLES_BUILD_JOBS:-4}
ARCHITECTURES=${BIBBLES_BETA_ARCHS:-universal}
[[ "$BUILD_NUMBER" =~ ^[1-9][0-9]{0,3}$ ]] || { echo "Invalid beta build number" >&2; exit 1; }
case "$ARCHITECTURES" in
  universal) ARCHS=(arm64 x86_64) ;;
  arm64) ARCHS=(arm64) ;;
  *) echo "BIBBLES_BETA_ARCHS must be universal or arm64" >&2; exit 1 ;;
esac
[[ -d "$DEVELOPER_DIR" ]] || { echo "Full Xcode is required for beta packaging" >&2; exit 1; }
xcrun --sdk macosx --show-sdk-platform-path >/dev/null 2>&1 \
  || { echo "Select full Xcode rather than Command Line Tools before packaging" >&2; exit 1; }
command -v node >/dev/null || { echo "Node.js is required for the billing test gate" >&2; exit 1; }
echo "Private beta only: ad-hoc signed, NOT notarized or approved for public distribution."
SWIFTC=$(xcrun --find swiftc)
TOOLCHAIN_ROOT=$(CDPATH= cd -- "$(dirname -- "$SWIFTC")/../.." && pwd)

# A distributable is created only after all local validation gates succeed.
sh "$PROJECT_DIR/scripts/check-phase1.sh"

VERSION=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$PROJECT_DIR/Resources/Info.plist")
OUTPUT=${BIBBLES_DMG_OUTPUT:-"$PROJECT_DIR/dist/Bibbles-$VERSION-beta-$ARCHITECTURES.dmg"}
[[ "$OUTPUT" = /* && "$OUTPUT" = *.dmg ]] || { echo "DMG output must be an absolute .dmg path" >&2; exit 1; }
[[ ! -e "$OUTPUT" && ! -e "$OUTPUT.sha256" ]] || { echo "Output already exists; choose a new BIBBLES_DMG_OUTPUT" >&2; exit 1; }
mkdir -p "$(dirname -- "$OUTPUT")"

STAGING_DIR=$(mktemp -d /private/tmp/bibbles-beta.XXXXXX)
cleanup() {
  case "$STAGING_DIR" in /private/tmp/bibbles-beta.*) /bin/rm -rf -- "$STAGING_DIR" ;; esac
}
trap cleanup EXIT
PAYLOAD="$STAGING_DIR/payload"
APP="$PAYLOAD/Bibbles.app"
RESOURCES="$APP/Contents/Resources"
mkdir -p "$APP/Contents/MacOS" "$RESOURCES"

BINARIES=()
for ARCH in "${ARCHS[@]}"; do
  swift build --package-path "$PROJECT_DIR" --configuration release --product Bibbles \
    --scratch-path "$PROJECT_DIR/.build/beta-spm" --triple "$ARCH-apple-macosx13.0" \
    --jobs "$BUILD_JOBS" -Xswiftc -DBIBBLES_DISTRIBUTION -Xswiftc -no-toolchain-stdlib-rpath
  BIN_PATH=$(swift build --package-path "$PROJECT_DIR" --configuration release \
    --scratch-path "$PROJECT_DIR/.build/beta-spm" --triple "$ARCH-apple-macosx13.0" --show-bin-path)
  cp "$BIN_PATH/Bibbles" "$STAGING_DIR/Bibbles-$ARCH"
  # SwiftPM can add a toolchain fallback independently of the compiler flag.
  # Remove only that known fallback from our staged copy, BEFORE final signing.
  python3 "$PROJECT_DIR/scripts/normalize-beta-rpaths.py" "$STAGING_DIR/Bibbles-$ARCH" \
    --architecture "$ARCH" --toolchain-root "$TOOLCHAIN_ROOT"
  strip -S "$STAGING_DIR/Bibbles-$ARCH"
  BINARIES+=("$STAGING_DIR/Bibbles-$ARCH")
  # SwiftPM dependency resource/privacy bundles, not the checkout or test data.
  for BUNDLE in "$BIN_PATH"/*.bundle; do
    [[ ! -d "$BUNDLE" ]] || ditto "$BUNDLE" "$RESOURCES/$(basename "$BUNDLE")"
  done
done

if [[ ${#BINARIES[@]} -gt 1 ]]; then
  lipo -create "${BINARIES[@]}" -output "$APP/Contents/MacOS/Bibbles"
else
  cp "${BINARIES[0]}" "$APP/Contents/MacOS/Bibbles"
fi
chmod 755 "$APP/Contents/MacOS/Bibbles"
cp "$PROJECT_DIR/Resources/Info.plist" "$APP/Contents/Info.plist"
/usr/libexec/PlistBuddy -c 'Set :CFBundleIdentifier com.bibbles.desktop.beta' "$APP/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion $BUILD_NUMBER" "$APP/Contents/Info.plist"
/usr/libexec/PlistBuddy -c 'Set :BibblesAppleSignInEnabled false' "$APP/Contents/Info.plist"
/usr/libexec/PlistBuddy -c 'Add :BibblesBuildChannel string private-beta' "$APP/Contents/Info.plist"
for ASSET in Bibbles.icns BrandMark.png BrandLogo.png; do
  [[ ! -f "$PROJECT_DIR/Resources/$ASSET" ]] || cp "$PROJECT_DIR/Resources/$ASSET" "$RESOURCES/$ASSET"
done
# Do not inherit a restrictive build-machine umask into a shared installer.
chmod -R u+rwX,go+rX,go-w "$APP"

# Apple silicon requires code integrity signing. Ad-hoc carries no Apple
# developer identity and is NOT notarization or a Developer ID signature.
codesign --force --deep --sign - --timestamp=none "$APP"
python3 "$PROJECT_DIR/scripts/verify-beta-bundle.py" "$APP" --architectures "${ARCHS[@]}"
cp "$PROJECT_DIR/docs/BETA_TESTING.md" "$PAYLOAD/Read Me.txt"
ln -s /Applications "$PAYLOAD/Applications"
hdiutil create -volname 'Bibbles Beta' -srcfolder "$PAYLOAD" -format UDZO "$OUTPUT"
hdiutil verify "$OUTPUT"
(cd "$(dirname -- "$OUTPUT")" && shasum -a 256 "$(basename -- "$OUTPUT")") > "$OUTPUT.sha256"
echo "Beta DMG: $OUTPUT"
echo "Checksum: $OUTPUT.sha256"
echo "Not notarized: successful integrity checks do not imply Gatekeeper acceptance."
