#!/bin/zsh
# Build Tact. Usage: scripts/build.sh [Debug|Release]
# The finished app ends up at build/<Config>/Tact.app
set -euo pipefail
cd "${0:A:h}/.."
CONFIG="${1:-Debug}"

command -v xcodegen >/dev/null || { echo "XcodeGen missing: brew install xcodegen"; exit 1; }
xcodegen generate --quiet

mkdir -p build
LOG=build/last-build.log
if ! xcodebuild -project Tact.xcodeproj -scheme Tact -configuration "$CONFIG" \
     -derivedDataPath build/DerivedData -destination 'platform=macOS' build > "$LOG" 2>&1; then
  grep -E "error:" "$LOG" | sort -u || tail -30 "$LOG"
  echo "BUILD FAILED (full log: $(pwd)/$LOG)"
  exit 1
fi
grep -E "warning: " "$LOG" | grep -v "appintentsmetadataprocessor" | sort -u || true
echo "BUILD SUCCEEDED"

mkdir -p "build/$CONFIG"
rm -rf "build/$CONFIG/Tact.app"
cp -R "build/DerivedData/Build/Products/$CONFIG/Tact.app" "build/$CONFIG/"
# Debug builds: re-sign ad-hoc with a designated requirement based on the bundle id
# instead of the binary's hash. macOS permissions (TCC) are tied to the designated
# requirement, so this keeps Accessibility granted across rebuilds. Use release.sh for
# Developer ID signing and notarization.
SIGINFO=$(codesign -dv "build/$CONFIG/Tact.app" 2>&1 || true)
if [[ "$CONFIG" == "Debug" && "$SIGINFO" == *"Signature=adhoc"* ]]; then
  codesign --force --sign - --options runtime \
    --entitlements Tact/Resources/TactDebug.entitlements \
    -r='designated => identifier "com.haptiker.Haptiker"' \
    "build/$CONFIG/Tact.app"
fi
echo "Built: $(pwd)/build/$CONFIG/Tact.app"
codesign -dv "build/$CONFIG/Tact.app" 2>&1 | grep -E "^(Identifier|Authority|Signature)" || true
