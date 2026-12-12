#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
output="${1:-.build/AppIcon.icns}"
mkdir -p "$(dirname "$output")"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
mkdir "$tmp/AppIcon.iconset"
swift Scripts/generate-icon.swift "$tmp/AppIcon.png"
for size in 16 32 128 256 512; do
    sips -z "$size" "$size" "$tmp/AppIcon.png" --out "$tmp/AppIcon.iconset/icon_${size}x${size}.png" >/dev/null
    retina=$((size * 2))
    sips -z "$retina" "$retina" "$tmp/AppIcon.png" --out "$tmp/AppIcon.iconset/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$tmp/AppIcon.iconset" -o "$output"
