#!/bin/zsh
# Forget Tact's Accessibility permission so you can grant it fresh.
# Needed when macOS shows Tact as "on" but it still isn't trusted
# (happens after the app's code signature changes, see CLAUDE.md).
set -euo pipefail
pkill -x Tact 2>/dev/null || true
tccutil reset Accessibility com.haptiker.Haptiker
echo "Accessibility permission reset. Relaunch with scripts/run.sh and grant it again."
