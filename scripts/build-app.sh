#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

# Produce a local, ad-hoc signed application. No Xcode project, provisioning
# profile, signing account, network dependency, installation or upload.
swift build -c release --arch arm64 --product StageTrack
bin="$(swift build -c release --arch arm64 --show-bin-path)"
mkdir -p dist
work="$(mktemp -d "$PWD/dist/.stagetrack.XXXXXX")"
trap 'rm -rf "$work"' EXIT
app="$work/StageTrack.app"
dest="$PWD/dist/StageTrack.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" "$work/StageTrack.iconset"
install -m 755 "$bin/StageTrack" "$app/Contents/MacOS/StageTrack"
install -m 644 Packaging/Info.plist "$app/Contents/Info.plist"
plutil -lint "$app/Contents/Info.plist"
version="$(plutil -extract CFBundleShortVersionString raw -o - "$app/Contents/Info.plist")"
build="$(plutil -extract CFBundleVersion raw -o - "$app/Contents/Info.plist")"
if [[ "$version" != "0.3.0" || "$build" != "3" ]]; then
    echo "Expected StageTrack 0.3.0 (build 3), found ${version} (${build})" >&2
    exit 1
fi
swift scripts/make-icon.swift "$work/StageTrack.iconset"
iconutil -c icns "$work/StageTrack.iconset" -o "$app/Contents/Resources/StageTrack.icns"
codesign --force --sign - --timestamp=none "$app"
codesign --verify --strict "$app"
lipo -verify_arch arm64 "$app/Contents/MacOS/StageTrack"

# Keep a working bundle intact until the replacement passes every check.
if [[ -e "$dest" || -L "$dest" ]]; then
    if [[ -L "$dest" || "$(plutil -extract CFBundleIdentifier raw -o - "$dest/Contents/Info.plist")" != "com.willsigmon.StageTrack" ]]; then
        echo "Refusing to replace unexpected output at $dest" >&2
        exit 1
    fi
    mv "$dest" "$work/previous.app"
fi
if ! mv "$app" "$dest"; then
    if [[ -d "$work/previous.app" ]]; then mv "$work/previous.app" "$dest"; fi
    exit 1
fi
printf 'Built %s (%s build %s)\n' "$dest" "$version" "$build"
