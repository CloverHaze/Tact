#!/bin/zsh
set -euo pipefail
cd "${0:A:h}/.."

fail() { print -u2 -- "$1"; exit 1; }

if [[ $# -lt 2 || $# -gt 3 ]]; then
    fail "Usage: $0 VERSION BUILD_NUMBER [stable|beta]"
fi
version=$1
build_number=$2
channel=${3:-stable}
[[ $version =~ '^[0-9]+\.[0-9]+\.[0-9]+$' && $build_number =~ '^[1-9][0-9]*$' ]] ||
    fail "Use a three-part version and a positive, increasing build number."
[[ $channel == stable || $channel == beta ]] || fail "Use stable or beta for the update channel."

: "${TACT_SIGNING_IDENTITY:?Set the Developer ID Application identity}"
: "${TACT_UPDATE_BASE_URL:?Set the HTTPS directory for appcast.xml and the DMGs}"
: "${TACT_SPARKLE_BIN:?Set the path to the Sparkle release bin directory}"
notary_profile=${TACT_NOTARY_PROFILE:-Tact}
key_account=${TACT_SPARKLE_ACCOUNT:-tact}
[[ $TACT_SIGNING_IDENTITY == 'Developer ID Application: '* ]] || fail "A Developer ID Application identity is required."
identities=$(security find-identity -v -p codesigning)
[[ $identities == *"\"$TACT_SIGNING_IDENTITY\""* ]] || fail "Developer ID Application identity is missing from the Keychain."
[[ $TACT_UPDATE_BASE_URL =~ '^https://[^/@:[:space:]?#]+(:[0-9]+)?/[-A-Za-z0-9._~/%]*$' ]] ||
    fail "Use an HTTPS directory URL without credentials, query, or fragment."
base_url="${TACT_UPDATE_BASE_URL%/}/"
key_tool="${TACT_SPARKLE_BIN:A}/generate_keys"
appcast_tool="${TACT_SPARKLE_BIN:A}/generate_appcast"
[[ -x $key_tool && -x $appcast_tool ]] || fail "Sparkle's generate_keys and generate_appcast are required."
public_key=$("$key_tool" --account "$key_account" -p)
[[ $public_key =~ '^[A-Za-z0-9+/]{43}=$' ]] || fail "Generate the Tact Sparkle key in Keychain first."
xcrun notarytool history --keychain-profile "$notary_profile" --output-format json >/dev/null

output="$PWD/build/releases"
feed="$output/feed"
name="Tact-$version-$build_number.dmg"
mkdir -p "$output"
[[ ! -e "$output/.release.lock" ]] || fail "A release is running or left a stale .release.lock directory."
mkdir "$output/.release.lock"
trap 'rmdir "$output/.release.lock"' EXIT
[[ ! -e "$feed/$name" ]] || fail "This version and build already exist in the feed."
if [[ -f "$feed/appcast.xml" ]]; then
    previous_builds=$(xmllint --xpath '//*[local-name()="version"]/text()' "$feed/appcast.xml")
    for previous in ${(f)previous_builds}; do
        [[ $previous =~ '^[1-9][0-9]*$' ]] || fail "Existing appcast contains a nonnumeric build number."
        (( build_number > previous )) || fail "Use a build number higher than every existing feed entry."
    done
fi

work=$(mktemp -d "$output/.release.XXXXXX")
print "Release work directory is $work"
xcodegen generate --quiet
xcodebuild -project Tact.xcodeproj -scheme Tact -configuration Release \
    -derivedDataPath "$work/DerivedData" -destination 'generic/platform=macOS' \
    CODE_SIGNING_ALLOWED=NO ARCHS=arm64 ONLY_ACTIVE_ARCH=NO \
    MARKETING_VERSION="$version" CURRENT_PROJECT_VERSION="$build_number" build

app="$work/Tact.app"
ditto "$work/DerivedData/Build/Products/Release/Tact.app" "$app"
plist="$app/Contents/Info.plist"
plutil -insert SUFeedURL -string "${base_url}appcast.xml" "$plist"
plutil -insert SUPublicEDKey -string "$public_key" "$plist"

sign_args=(--force --timestamp --options runtime --sign "$TACT_SIGNING_IDENTITY")
framework="$app/Contents/Frameworks/Sparkle.framework"
[[ -d "$framework/Versions" ]] || fail "The Release build did not embed the Sparkle framework."
# Sign the independent helper tools and nested bundles before the framework and app.
for framework_version in "$framework"/Versions/*(/N); do
    [[ -L $framework_version ]] && continue
    if [[ -f "$framework_version/Autoupdate" ]]; then
        codesign "${sign_args[@]}" --preserve-metadata=entitlements "$framework_version/Autoupdate"
    fi
    while IFS= read -r -d '' helper; do
        codesign "${sign_args[@]}" --preserve-metadata=entitlements "$helper"
    done < <(find "$framework_version" -depth -type d \( -name '*.xpc' -o -name '*.app' \) -print0)
    codesign "${sign_args[@]}" "$framework_version"
done
codesign "${sign_args[@]}" --entitlements Tact/Resources/Tact.entitlements "$app"
codesign --verify --deep --strict --verbose=2 "$app"

notarize() {
    local artifact=$1 report=$2 notary_status submission
    if ! xcrun notarytool submit "$artifact" --keychain-profile "$notary_profile" \
            --wait --timeout 30m --output-format json > "$report"; then
        print -u2 "Notary submission failed or timed out. See $report."
        return 1
    fi
    notary_status=$(plutil -extract status raw "$report")
    if [[ $notary_status != Accepted ]]; then
        submission=$(plutil -extract id raw "$report")
        xcrun notarytool log "$submission" --keychain-profile "$notary_profile" "$report.log"
        fail "Notary status $notary_status. See $report.log."
    fi
}

ditto -c -k --keepParent "$app" "$work/Tact-notary.zip"
notarize "$work/Tact-notary.zip" "$work/app-notary.json"
xcrun stapler staple "$app"
xcrun stapler validate "$app"

dmg="$work/$name"
scripts/package-dmg.sh "$app" "$dmg"
codesign --force --timestamp --sign "$TACT_SIGNING_IDENTITY" "$dmg"
notarize "$dmg" "$work/dmg-notary.json"
xcrun stapler staple "$dmg"
xcrun stapler validate "$dmg"
codesign --verify --strict "$dmg"

next_feed="$work/feed"
mkdir "$next_feed"
if [[ -d $feed ]]; then ditto "$feed" "$next_feed"; fi
cp "$dmg" "$next_feed/$name"
if [[ -n ${TACT_RELEASE_NOTES:-} ]]; then
    cp "$TACT_RELEASE_NOTES" "$next_feed/${name:r}.md"
fi
channel_args=()
if [[ $channel == beta ]]; then channel_args=(--channel beta); fi
"$appcast_tool" --account "$key_account" --download-url-prefix "$base_url" \
    --maximum-deltas 0 --maximum-versions 0 --embed-release-notes \
    --versions "$build_number" "${channel_args[@]}" "$next_feed"
signed_item="//*[local-name()='enclosure' and @url='${base_url}${name}']/@*[local-name()='edSignature']"
xmllint --xpath "$signed_item" "$next_feed/appcast.xml" >/dev/null ||
    fail "Sparkle did not include a signed enclosure for the new DMG."

# Only promote the final artifacts after signing, notarization, and appcast checks.
mkdir -p "$feed"
mv "$next_feed/$name" "$feed/$name"
mv -f "$next_feed/appcast.xml" "$feed/appcast.xml"
print "Ready to upload $feed/$name and $feed/appcast.xml"
