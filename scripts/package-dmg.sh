#!/bin/zsh
set -euo pipefail

local_preview=false
if [[ ${1:-} == --local ]]; then
    local_preview=true
    shift
fi
if [[ $# -ne 2 || ! -d $1/Contents || $2 != *.dmg ]]; then
    print -u2 "Usage: $0 [--local] Tact.app output.dmg"
    exit 2
fi

app=${1:A}
output=${2:A}
[[ ! -e $output ]] || { print -u2 "Output already exists: $output"; exit 1; }
/usr/bin/codesign --verify --deep --strict "$app"
volume_name=Tact
if $local_preview; then
    volume_name="Tact Local Preview"
else
    xcrun stapler validate "$app"
fi

mkdir -p "${output:h}"
staging=$(mktemp -d "${output:h}/.tact-dmg.XXXXXX")
trap 'rm -rf -- "$staging"' EXIT
mkdir "$staging/contents"
ditto "$app" "$staging/contents/Tact.app"
ln -s /Applications "$staging/contents/Applications"

if hdiutil create -srcfolder "$staging/contents" -volname "$volume_name" -fs HFS+ \
        -format UDZO "$staging/installer.dmg"; then
    hdiutil verify "$staging/installer.dmg"
elif $local_preview; then
    # makehybrid attaches Finder metadata to every file on its HFS volume.
    # A ZIP preserves the signed app without importing that metadata on copy.
    print "Creating a local HFS image with the app in a ZIP."
    mkdir "$staging/hybrid"
    ditto -c -k --keepParent "$app" "$staging/hybrid/Tact.zip"
    ln -s /Applications "$staging/hybrid/Applications"
    hdiutil makehybrid -hfs -hfs-volume-name "$volume_name" -hfs-openfolder "$staging/hybrid" \
        -o "$staging/preview.dmg" "$staging/hybrid"
    mv "$staging/preview.dmg" "$staging/installer.dmg"
else
    exit 1
fi
mv "$staging/installer.dmg" "$output"
print -r -- "$output"
