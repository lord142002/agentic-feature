#!/bin/sh
# Refresh the Screen Agent preview while preserving its development signing identity.
set -eu
project=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
preview="$project/.build/screen-agent-preview/Bibbles Screen Agent.app"
[ -d "$preview" ] || { echo "Existing Screen Agent preview required." >&2; exit 1; }
identity=${BIBBLES_CODESIGN_IDENTITY:-$(security find-identity -v -p codesigning | awk '/"Apple Development:/ {print $2}')}
case "$identity" in
  ''|-|*'
'*) echo "Select one development signing identity with BIBBLES_CODESIGN_IDENTITY." >&2; exit 1 ;;
esac
export DEVELOPER_DIR=${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}
swift build --package-path "$project" --disable-sandbox --product Bibbles --jobs 4
bin=$(swift build --package-path "$project" --show-bin-path --disable-sandbox)
stage=$(mktemp -d "$(dirname "$preview")/.update.XXXXXXXX")
bundle="$stage/Bibbles Screen Agent.app"
ditto "$preview" "$bundle"
cp "$bin/Bibbles" "$bundle/Contents/MacOS/Bibbles"
codesign --force --deep --sign "$identity" "$bundle"
codesign --verify --deep --strict "$bundle"
# Once certificate-signed, reject an accidental change of identity.
if codesign -dv --verbose=4 "$preview" 2>&1 | grep -q '^Authority='; then
  requirement=$(codesign -dr - "$preview" 2>&1 | sed -n 's/^designated => //p')
  [ -n "$requirement" ]
  codesign --verify -R="$requirement" "$bundle"
fi
backup=$(mktemp -d /private/tmp/bibbles-preview-backup.XXXXXXXX)
mv "$preview" "$backup/Previous.app"
if ! mv "$bundle" "$preview"; then mv "$backup/Previous.app" "$preview"; exit 1; fi
rmdir "$stage"
echo "$preview"
