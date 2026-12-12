#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
if [[ "$(uname -m)" != arm64 ]]; then
    echo "The bundled MediaRemote adapter requires Apple Silicon." >&2
    exit 1
fi
vendor="$PWD/Vendor/media-control/0.9.1"
swift build -c release --jobs "${BUILD_JOBS:-4}"
binary="$(swift build -c release --show-bin-path)/AURA"
stage="$(mktemp -d "$PWD/.build/package.XXXXXXXX")"
trap 'rm -rf "$stage"' EXIT
app="$stage/AURA.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources/Media" dist
install -m 755 "$binary" "$app/Contents/MacOS/AURA"
cp Info.plist "$app/Contents/Info.plist"
printf 'APPL????' > "$app/Contents/PkgInfo"
./Scripts/build-icon.sh "$app/Contents/Resources/AppIcon.icns"
cp THIRD-PARTY-NOTICES.txt "$app/Contents/Resources/"
for dir in bin lib Frameworks; do
    ditto "$vendor/$dir" "$app/Contents/Resources/Media/$dir"
done
# Local builds use ad-hoc signing by default. CI and release skip bundle signing.
case "${SIGN_APP:-1}" in
    1)
        codesign --force --sign "${CODE_SIGN_IDENTITY:--}" "$app"
        codesign --verify --deep --strict "$app"
        ;;
    0)
        echo "Skipping application signing"
        ;;
    *)
        echo "SIGN_APP must be 0 or 1" >&2
        exit 1
        ;;
esac
"$app/Contents/Resources/Media/bin/media-control" version
version="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' Info.plist)"
archive="$PWD/dist/AURA-${version}-macOS-arm64.zip"
ditto -c -k --sequesterRsrc --keepParent "$app" "$stage/AURA.zip"
unzip -tq "$stage/AURA.zip"
# Replace the prior app only after the new bundle and ZIP are verified.
if [[ -e AURA.app ]]; then mv AURA.app "$stage/previous.app"; fi
if ! mv "$app" AURA.app; then
    [[ ! -e "$stage/previous.app" ]] || mv "$stage/previous.app" AURA.app
    exit 1
fi
mv -f "$stage/AURA.zip" "$archive"
(cd dist && shasum -a 256 "$(basename "$archive")" > "$(basename "$archive").sha256")
echo "Built $PWD/AURA.app"
echo "Archive: $archive"
