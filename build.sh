#!/bin/bash
set -euo pipefail

cd "$(dirname "$0")"
swift build -c release
binary_directory=$(swift build -c release --show-bin-path)

mkdir -p build
staging=$(mktemp -d "$PWD/build/.wet-sign.XXXXXX")
trap 'rm -rf "$staging"' EXIT

app="$staging/Wet Sign.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" "$staging/AppIcon.iconset"
install -m 755 "$binary_directory/WetSign" "$app/Contents/MacOS/WetSign"
install -m 644 Resources/Info.plist "$app/Contents/Info.plist"
deployment_target=$(/usr/libexec/PlistBuddy -c 'Print :LSMinimumSystemVersion' Resources/Info.plist)
Scripts/build-zsign.sh "$app/Contents" "$deployment_target"
Scripts/build-cloudflared.sh "$app/Contents"

swiftc -parse-as-library Scripts/make-icon.swift -o "$staging/make-icon"
"$staging/make-icon" Resources/WetSignStampSource.png \
    "$staging/AppIcon.png" "$app/Contents/Resources/WetSignStamp.png"
for size in 16 32 128 256 512; do
    retina=$((size * 2))
    sips -z "$size" "$size" "$staging/AppIcon.png" --out "$staging/AppIcon.iconset/icon_${size}x${size}.png" >/dev/null
    sips -z "$retina" "$retina" "$staging/AppIcon.png" --out "$staging/AppIcon.iconset/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$staging/AppIcon.iconset" -o "$app/Contents/Resources/AppIcon.icns"

codesign --force --sign - "$app/Contents/MacOS/zsign"
codesign --force --sign - "$app/Contents/MacOS/cloudflared"
codesign --force --sign - "$app"
codesign --verify --deep --strict "$app"
destination="$PWD/build/Wet Sign.app"
if [[ -d "$destination" ]]; then
    mv "$destination" "$staging/previous.app"
fi
if ! mv "$app" "$destination"; then
    if [[ -d "$staging/previous.app" ]]; then
        mv "$staging/previous.app" "$destination"
    fi
    exit 1
fi
printf '%s\n' "$destination"
