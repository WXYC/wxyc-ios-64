#!/bin/sh
#
# shell-script-tests-gate.sh
#
# Prints "true" when the macOS job in .github/workflows/shell-script-tests.yml
# should run for the changes between <base> and <head>, "false" otherwise (#1250).
# The workflow's path filter admits every pbxproj edit so a posthog-ios
# requirement change is seen; this gate drops the ones that leave that
# requirement alone. Plain POSIX sh so the ubuntu pre-job can run it.
#
# Usage:
#   scripts/shell-script-tests-gate.sh <base> <head>

set -eu

base="$1"
head="$2"
pbxproj=WXYC.xcodeproj/project.pbxproj

# Fail closed: if either commit cannot be resolved (a new-branch push has an
# all-zero "before", a force-push can orphan it), run the macOS job rather than
# skip it silently.
if ! git rev-parse --verify -q "$base^{commit}" >/dev/null || ! git rev-parse --verify -q "$head^{commit}" >/dev/null; then
    echo true
    exit 0
fi

files=$(git diff --name-only "$base" "$head")

# Everything in the workflow's filter except the pbxproj. Keep in sync with
# pull_request.paths and push.paths in .github/workflows/shell-script-tests.yml;
# scripts/tests/test-shell-script-tests-gate.sh fails when they drift.
if printf '%s\n' "$files" | grep -Eq '^(\.github/scripts/|scripts/|ci_scripts/|build_and_upload\.sh$|Shared/Analytics/Package\.swift$|WXYC/iOS/Assets/Info\.plist$|WXYC/WatchXYC/WatchXYC-Info\.plist$|WXYC/WXYC TV/WXYC-TV-Info\.plist$|\.github/workflows/shell-script-tests\.yml$)'; then
    echo true
    exit 0
fi

# The posthog-ios reference entry, which ends at the first "};" at entry depth.
posthog_entry() {
    git show "$1:$pbxproj" 2>/dev/null | sed -n '/XCRemoteSwiftPackageReference "posthog-ios" \*\/ = {/,/^\t\t};/p' || true
}

if printf '%s\n' "$files" | grep -Fxq "$pbxproj" && [ "$(posthog_entry "$base")" != "$(posthog_entry "$head")" ]; then
    echo true
else
    echo false
fi
