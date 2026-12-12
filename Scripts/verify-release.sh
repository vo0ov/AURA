#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
version="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' Info.plist)"
archive="AURA-${version}-macOS-arm64.zip"
(cd dist && shasum -a 256 -c "$archive.sha256" && unzip -tq "$archive")

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
ditto -x -k "dist/$archive" "$tmp"
app="$tmp/AURA.app"
plist="$app/Contents/Info.plist"
plutil -lint "$plist"
test "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$plist")" = "$version"
test "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$plist")" = com.vo0ov.aura
test "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIconFile' "$plist")" = AppIcon.icns
test -s "$app/Contents/Resources/AppIcon.icns"
test -s "$app/Contents/Resources/THIRD-PARTY-NOTICES.txt"
test -x "$app/Contents/MacOS/AURA"
lipo -verify_arch arm64 "$app/Contents/MacOS/AURA"
media="$app/Contents/Resources/Media"
test -x "$media/bin/media-control"
test -f "$media/lib/media-control/mediaremote-adapter.pl"
test -x "$media/lib/media-control/MediaRemoteAdapterTestClient"
test -x "$media/Frameworks/MediaRemoteAdapter.framework/MediaRemoteAdapter"
lipo -verify_arch arm64 "$media/Frameworks/MediaRemoteAdapter.framework/MediaRemoteAdapter"
codesign --verify --strict --verbose=2 "$media/Frameworks/MediaRemoteAdapter.framework"
codesign --verify --strict --verbose=2 "$media/lib/media-control/MediaRemoteAdapterTestClient"
codesign --verify --deep --strict --verbose=2 "$app"
"$media/bin/media-control" version
echo "Verified $archive"
