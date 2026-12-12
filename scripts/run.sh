#!/bin/zsh
# Build (Debug), quit any running copy, and launch the fresh one.
set -euo pipefail
cd "${0:A:h}/.."
scripts/build.sh Debug
pkill -x Tact 2>/dev/null && sleep 0.5 || true
open build/Debug/Tact.app
echo "Tact launched. Look for its icon in the menu bar."
