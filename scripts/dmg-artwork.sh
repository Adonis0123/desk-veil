#!/bin/sh
# Renders the styled Retina DMG background and copies the offline bilingual install guide into <output-dir>.
set -eu

[ $# -ge 1 ] || {
    echo "usage: sh scripts/dmg-artwork.sh <output-dir>" >&2
    exit 2
}

OUT="$1"
mkdir -p "$OUT"
swift packaging/dmg/Background.swift "$OUT"
install -m 644 packaging/dmg/Help.html "$OUT/Help 安装帮助.html"
