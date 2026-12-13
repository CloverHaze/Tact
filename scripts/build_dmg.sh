#!/bin/zsh
# Build a locally signed (ad-hoc) universal Tact app and package it as a DMG.
set -euo pipefail
cd "${0:A:h}/.."
version=${1:-0.1.0}
[[ $version =~ '^[0-9]+\.[0-9]+\.[0-9]+$' ]] || {
    print -u2 "Usage: $0 [version] (for example: 1.0.0)"
    exit 2
}

command -v xcodegen >/dev/null || { print -u2 "XcodeGen missing: brew install xcodegen"; exit 1; }
command -v xcodebuild >/dev/null || { print -u2 "Xcode is required to build Tact."; exit 1; }

xcodegen generate --quiet

derived_data="$PWD/build/DerivedData"
products="$derived_data/Build/Products/Release"
xcodebuild -project Tact.xcodeproj -scheme Tact -configuration Release \
    -derivedDataPath "$derived_data" -destination 'generic/platform=macOS' \
    CODE_SIGNING_ALLOWED=YES CODE_SIGN_IDENTITY=- ARCHS='arm64 x86_64' \
    ONLY_ACTIVE_ARCH=NO MARKETING_VERSION="$version" CURRENT_PROJECT_VERSION=1 build

app="$products/Tact.app"
[[ -d "$app/Contents" ]] || { print -u2 "Build did not produce $app"; exit 1; }
codesign --verify --deep --strict "$app"
lipo "$app/Contents/MacOS/Tact" -verify_arch arm64 x86_64

mkdir -p build/releases
staging=$(mktemp -d "$PWD/build/releases/.tact-build.XXXXXX")
trap 'rm -rf -- "$staging"' EXIT
temporary_dmg="$staging/Tact.dmg"
scripts/package-dmg.sh --local "$app" "$temporary_dmg"
if ! hdiutil verify "$temporary_dmg"; then
    # makehybrid images have no UDIF checksum, so verify their mount and payload.
    mountpoint="$staging/mounted-image"
    mkdir "$mountpoint"
    hdiutil attach -readonly -nobrowse -mountpoint "$mountpoint" "$temporary_dmg"
    if [[ ! -d "$mountpoint/Tact.app" && ! -f "$mountpoint/Tact.zip" ]]; then
        hdiutil detach -quiet "$mountpoint" || true
        print -u2 "Mounted DMG does not contain Tact.app or Tact.zip."
        exit 1
    fi
    hdiutil detach -quiet "$mountpoint"
fi
mv -f -- "$temporary_dmg" build/releases/Tact.dmg
print "Built and verified: $PWD/build/releases/Tact.dmg"
