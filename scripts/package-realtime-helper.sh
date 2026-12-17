#!/bin/sh
# Optional macOS developer build. Freeze the bridge and local decoder into one
# relocatable folder. Keep Python and the packaging tools out of the client.
set -eu
project=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
cd "$project"
[ "$(uname -s)" = Darwin ] || { echo "BibblesMedia requires macOS" >&2; exit 1; }
work="$project/.build/realtime-helper-work"
output="$project/.build/realtime-helper"
venv="$project/.build/realtime-helper-venv"
mkdir -p "$work" "$output"
export PYINSTALLER_CONFIG_DIR="$project/.build/realtime-helper-cache"
# Python 3.13 removed audioop. The pinned provider adapter uses its PCM resampler.
if [ ! -x "$venv/bin/python" ]; then
    python3.12 -m venv "$venv"
fi
python="$venv/bin/python"
"$python" -IB -c 'import sys; assert sys.version_info[:2] == (3, 12), "BibblesMedia needs Python 3.12"'
install_tools() {
    "$python" -I -m pip install --disable-pip-version-check --only-binary=:all: \
        -r "$project/Tools/Realtime/requirements-packaging.txt" "$@"
}
install_tools --no-index >/dev/null 2>&1 || install_tools
"$python" -I -m pip check
identity=${BIBBLES_CODESIGN_IDENTITY:-$(security find-identity -v -p codesigning | awk '/"Apple Development:/ {print $2}')}
case "$identity" in
    *'
'*) echo "Select one signing identity with BIBBLES_CODESIGN_IDENTITY" >&2; exit 1 ;;
    ''|-) identity=-; echo "No development identity. Signing for local testing only." >&2 ;;
esac
# PyAV's native extension registers its own submodules dynamically.
"$python" -I -m PyInstaller --onedir --name BibblesMedia --noconfirm \
    --distpath "$output" --workpath "$work" --specpath "$work" \
    --hidden-import av._bundle --hidden-import _cffi_backend --collect-submodules av \
    --log-level WARN "$project/Tools/Realtime/packaged_helper.py"
bundle="$output/BibblesMedia"
binary="$bundle/BibblesMedia"
# PyInstaller ad-hoc signs binaries during collection. For development, sign
# inside-out with the same identity as the parent and no timestamp server.
if [ "$identity" != - ]; then
    find "$bundle/_internal" -type f \( -name '*.so' -o -name '*.dylib' \) \
        -exec codesign --force --options runtime --timestamp=none --sign "$identity" {} +
    codesign --force --options runtime --timestamp=none --sign "$identity" "$bundle/_internal/Python.framework"
    codesign --force --options runtime --timestamp=none --sign "$identity" "$binary"
fi
codesign --verify --strict "$binary"
"$binary" self-test
echo "$bundle"
