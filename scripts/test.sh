#!/bin/zsh
# Run the unit tests for the pure-Swift core (gesture logic etc.).
set -euo pipefail
cd "${0:A:h}/../Packages/TactCore"
swift test
