#!/bin/sh
# Builds the release binaries and copies them to build/bin.noindex/.
# The app bundle takes the headless helper from there (see .agents/macos-app.json).
set -eu
cd "$(dirname "$0")/.."

ARCH="${DESKVEIL_ARCH:-arm64}"
swift build -c release --arch "$ARCH" --product DeskVeil
swift build -c release --arch "$ARCH" --product desk-veil
BIN="$(swift build -c release --arch "$ARCH" --show-bin-path)"

# .noindex keeps Spotlight and Launch Services from registering the raw GUI binary.
OUT="build/bin.noindex"
mkdir -p "$OUT"
REPO_ROOT="$(pwd -P)"
for name in DeskVeil desk-veil; do
    if [ ! -f "$BIN/$name" ] || [ -L "$BIN/$name" ]; then
        echo "stage.sh: $name was not built as a regular file. Run 'swift build -c release' to see why." >&2
        exit 1
    fi
    install -m 755 "$BIN/$name" "$OUT/$name"
    # Strip N_OSO debug symbols so release binaries do not embed the builder's checkout path.
    xcrun strip -S "$OUT/$name"
    if grep -aFq -- "$REPO_ROOT" "$OUT/$name" || { [ -n "${HOME:-}" ] && grep -aFq -- "$HOME" "$OUT/$name"; }; then
        echo "stage.sh: $OUT/$name still contains local checkout or home path strings after strip." >&2
        exit 1
    fi
done
echo "staged $OUT/DeskVeil and $OUT/desk-veil ($ARCH)"
