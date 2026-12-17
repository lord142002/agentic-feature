#!/bin/sh
# Build and sign a separate developer app for the agent migration.
set -eu
project=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
build_root="$project/.build/agentic-parity"
name="Bibbles Agentic Dev"
if [ "${BIBBLES_WEBRTC:-0}" = 1 ]; then
  name="Bibbles Realtime"
  build_root="$project/.build/bibbles-realtime"
  runtime="$project/.build/rtc-python"
  if [ ! -x "$runtime/bin/python" ]; then
    python3 -m venv "$runtime"
  fi
  "$runtime/bin/python" -m pip --disable-pip-version-check install --only-binary=:all: -r "$project/Tools/Realtime/requirements.txt"
fi
preview="$build_root/$name.app"
identity=${BIBBLES_CODESIGN_IDENTITY:-$(security find-identity -v -p codesigning | awk '/"Apple Development:/ {print $2}')}
case "$identity" in
  ''|-|*'
'*) echo "Select one development signing identity with BIBBLES_CODESIGN_IDENTITY." >&2; exit 1 ;;
esac
export DEVELOPER_DIR=${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}
swift build --package-path "$project" --disable-sandbox --product Bibbles --jobs 4 -Xswiftc -DBIBBLES_DEVELOPER
bin=$(swift build --package-path "$project" --show-bin-path --disable-sandbox)
mkdir -p "$build_root"
stage=$(mktemp -d "$(dirname "$preview")/.update.XXXXXXXX")
bundle="$stage/$name.app"
mkdir -p "$bundle/Contents/MacOS" "$bundle/Contents/Resources"
cp "$project/Resources/Info.plist" "$bundle/Contents/Info.plist"
for asset in Bibbles.icns BrandMark.png BrandLogo.png; do
  cp "$project/Resources/$asset" "$bundle/Contents/Resources/"
done
for resource in "$bin"/*PostHog*.bundle "$bin"/*PHPLCrashReporter*.bundle; do
  [ ! -d "$resource" ] || ditto "$resource" "$bundle/Contents/Resources/$(basename "$resource")"
done
/usr/libexec/PlistBuddy -c 'Set :CFBundleIdentifier com.bibbles.desktop.agentic.dev' "$bundle/Contents/Info.plist"
/usr/libexec/PlistBuddy -c 'Set :CFBundleName Bibbles Agentic Dev' "$bundle/Contents/Info.plist"
mkdir -p "$bundle/Contents/Resources"
if [ -d "$project/Resources/AppLogos" ]; then
  ditto "$project/Resources/AppLogos" "$bundle/Contents/Resources/AppLogos"
fi
/usr/libexec/PlistBuddy -c 'Add :NSContactsUsageDescription string Import your contact card into My Details for local form filling.' "$bundle/Contents/Info.plist"
cp "$bin/Bibbles" "$bundle/Contents/MacOS/Bibbles"
if [ "${BIBBLES_WEBRTC:-0}" = 1 ]; then
  mkdir -p "$bundle/Contents/Frameworks"
  if [ "${BIBBLES_BUNDLE_MEDIA:-0}" = 1 ]; then
    helper="$project/.build/realtime-helper/BibblesMedia"
    # A valid ad hoc signature or another certificate from the same team
    # isn't sufficient. Resolve named identities to the exact leaf fingerprint.
    fingerprint="$identity"
    if ! printf '%s\n' "$fingerprint" | grep -Eq '^[[:xdigit:]]{40}$'; then
      fingerprint=$(security find-identity -v -p codesigning | awk -F '"' -v name="$identity" '
        $2 == name { split($1, fields, " "); print fields[2] }
      ')
      if [ "${#fingerprint}" -ne 40 ] || ! printf '%s\n' "$fingerprint" | grep -Eq '^[[:xdigit:]]{40}$'; then
        echo "Select one signing certificate by full name or SHA-1 in BIBBLES_CODESIGN_IDENTITY." >&2
        exit 1
      fi
    fi
    verify_helper() {
      codesign --verify --strict -R="certificate leaf = H\"$fingerprint\"" "$helper/BibblesMedia"
    }
    if [ ! -x "$helper/BibblesMedia" ] || [ "$project/Tools/Realtime/bridge.py" -nt "$helper/BibblesMedia" ] ||
       [ "$project/Tools/Realtime/openrouter.py" -nt "$helper/BibblesMedia" ] ||
       [ "$project/Tools/Realtime/quick_scroll.py" -nt "$helper/BibblesMedia" ] ||
       [ "$project/Tools/Realtime/packaged_helper.py" -nt "$helper/BibblesMedia" ] ||
       [ "$project/Tools/Realtime/requirements.txt" -nt "$helper/BibblesMedia" ] ||
       [ "$project/Tools/Realtime/requirements-packaging.txt" -nt "$helper/BibblesMedia" ] ||
       [ "$project/scripts/package-realtime-helper.sh" -nt "$helper/BibblesMedia" ] ||
       ! verify_helper 2>/dev/null; then
      BIBBLES_CODESIGN_IDENTITY="$fingerprint" sh "$project/scripts/package-realtime-helper.sh"
      verify_helper
    fi
    # A PyInstaller directory contains Python data and extension modules.
    # Keep its signed tree intact. It is not a Frameworks bundle.
    ditto "$helper" "$bundle/Contents/Resources/BibblesMedia"
    codesign --verify --strict -R="certificate leaf = H\"$fingerprint\"" "$bundle/Contents/Resources/BibblesMedia/BibblesMedia"
  fi
  ditto "$bin/WebRTC.framework" "$bundle/Contents/Frameworks/WebRTC.framework"
  codesign --force --sign "$identity" "$bundle/Contents/Frameworks/WebRTC.framework"
  "$runtime/bin/python" "$project/Tools/Realtime/prepare_scroll.py" "$bundle/Contents/Resources"
  codesign --force --sign "$identity" "$bundle/Contents/Resources/libvosk.dyld"
  cp "$project/Tools/Realtime/quick_scroll.py" "$project/Tools/Realtime/bridge.py" "$project/Tools/Realtime/openrouter.py" "$bundle/Contents/Resources/"
  /usr/libexec/PlistBuddy -c 'Set :CFBundleName Bibbles Realtime' "$bundle/Contents/Info.plist"
fi
codesign --force --deep --sign "$identity" "$bundle"
codesign --verify --deep --strict "$bundle"
if [ -x "$bundle/Contents/Resources/BibblesMedia/BibblesMedia" ]; then
  "$bundle/Contents/Resources/BibblesMedia/BibblesMedia" self-test
fi
# Once certificate-signed, reject an accidental change of identity.
if codesign -dv --verbose=4 "$preview" 2>&1 | grep -q '^Authority='; then
  requirement=$(codesign -dr - "$preview" 2>&1 | sed -n 's/^designated => //p')
  [ -n "$requirement" ]
  codesign --verify -R="$requirement" "$bundle"
fi
if [ -d "$preview" ]; then
  backup=$(mktemp -d /private/tmp/bibbles-agentic-backup.XXXXXXXX)
  mv "$preview" "$backup/Previous.app"
fi
if ! mv "$bundle" "$preview"; then
  if [ -n "${backup:-}" ]; then mv "$backup/Previous.app" "$preview"; fi
  exit 1
fi
rmdir "$stage"
echo "$preview"
