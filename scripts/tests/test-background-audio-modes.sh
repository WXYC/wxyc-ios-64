#!/bin/zsh
#
# test-background-audio-modes.sh
#
# Every radio app target must declare the "audio" background mode (#1263), or
# the system suspends the app and cuts off the stream when it leaves the
# foreground: wrist-down on Apple Watch, the Home Screen on Apple TV. Reads the
# Info.plist sources, which these targets use as is: none of them sets
# GENERATE_INFOPLIST_FILE, so an INFOPLIST_KEY_UIBackgroundModes build setting
# would have no effect.
#
# Run directly:
#   zsh scripts/tests/test-background-audio-modes.sh

set -uo pipefail

SCRIPT_DIR="${0:A:h}"
REPO_ROOT="${SCRIPT_DIR:h:h}"

source "${REPO_ROOT}/scripts/tests/harness.zsh"

typeset -A PLISTS=(
    WXYC      "WXYC/iOS/Assets/Info.plist"
    WatchXYC  "WXYC/WatchXYC/WatchXYC-Info.plist"
    "WXYC TV" "WXYC/WXYC TV/WXYC-TV-Info.plist"
)

for target in "${(@ko)PLISTS}"; do
    plist="${PLISTS[$target]}"
    modes=$(plutil -extract UIBackgroundModes json -o - "${REPO_ROOT}/${plist}" 2>&1)
    expect_contains "$target declares the audio background mode in $plist" "$modes" '"audio"'
done

summarize
