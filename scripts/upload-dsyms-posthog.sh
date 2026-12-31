#!/bin/zsh
#
# upload-dsyms-posthog.sh
#
# Uploads the dSYMs this build produced to PostHog (project 134292, WXYC iOS),
# which symbolicates exception stacks server-side. Run by the "Upload Debug
# Symbols to PostHog" build phase on the WXYC target, on every build. Only an
# archive or a Release build uploads; any other build prints a `note:`.
#
# Warn, never fail: a missed upload is a `warning:`, archives included, and the
# build continues. Every failure path below exits 0. This is the only upload, so
# a release that missed it reports crashes without function names until its dSYMs
# are uploaded by hand. build_and_upload.sh does not print this phase's output.
#
# Environment:
#   ACTION, CONFIGURATION    supplied by Xcode; decide whether this build uploads.
#                            ACTION is `install` for an archive
#   DWARF_DSYM_FOLDER_PATH   supplied by Xcode; the folder holding this build's dSYMs
#   DWARF_DSYM_FILE_NAME, PRODUCT_BUNDLE_IDENTIFIER, MARKETING_VERSION,
#   CURRENT_PROJECT_VERSION  supplied by Xcode; name the release (see below)
#   POSTHOG_CLI_API_KEY      optional; read from ~/.posthog-cli.env when unset,
#                            because Xcode.app does not inherit a shell's environment
#   POSTHOG_CLI_SEARCH_DIRS  optional, colon-separated; prefixes to check for
#                            posthog-cli beyond PATH. See the default.
#
# Tested by scripts/tests/test-upload-dsyms-posthog.sh.

set -uo pipefail

# The WXYC target makes a dSYM in every configuration, and all but Debug use the
# release's bundle identifier and version, so without this check a local run or
# test build would upload to the production project under a release's name.
if [[ "${ACTION:-}" != install && "${CONFIGURATION:-}" != Release ]]; then
    echo "note: not an archive or a Release build; skipping PostHog debug symbol upload"
    exit 0
fi

if [ -z "${POSTHOG_CLI_API_KEY:-}" ] && [ -r ~/.posthog-cli.env ]; then set -a; . ~/.posthog-cli.env; set +a; fi

export POSTHOG_CLI_PROJECT_ID=134292

# A build phase under Xcode.app gets a PATH without /opt/homebrew/bin, where
# Homebrew installs on Apple Silicon.
# `=` and not `:=` so the tests can pass an explicit empty string.
: ${POSTHOG_CLI_SEARCH_DIRS=/opt/homebrew/bin:/usr/local/bin}

resolve_posthog_cli() {
    local candidate dir
    candidate="$(command -v posthog-cli 2>/dev/null)"
    if [[ -n "$candidate" && -x "$candidate" ]]; then
        print -r -- "$candidate"
        return 0
    fi
    for dir in ${(s.:.)POSTHOG_CLI_SEARCH_DIRS}; do
        if [[ -x "${dir}/posthog-cli" ]]; then
            print -r -- "${dir}/posthog-cli"
            return 0
        fi
    done
    return 1
}

if ! posthog_cli=$(resolve_posthog_cli); then
    echo "warning: posthog-cli not found; install with: brew install posthog/tap/posthog-cli"
    exit 0
fi

if [[ -z "${POSTHOG_CLI_API_KEY:-}" ]]; then
    echo "warning: no POSTHOG_CLI_API_KEY; put POSTHOG_CLI_API_KEY=... in ~/.posthog-cli.env, skipping PostHog debug symbol upload"
    exit 0
fi

# posthog-cli exits 0 when it finds nothing to upload, so check for dSYMs first:
# otherwise the closing note would report an upload that never happened.
dsym_folder="${DWARF_DSYM_FOLDER_PATH:-}"
missing_dsyms=""
if [[ -z "$dsym_folder" ]]; then
    missing_dsyms="DWARF_DSYM_FOLDER_PATH is not set"
elif [[ ! -d "$dsym_folder" ]]; then
    missing_dsyms="${dsym_folder} does not exist"
else
    dsym_bundles=("$dsym_folder"/*.dSYM(N))
    if (( ${#dsym_bundles} == 0 )); then
        missing_dsyms="no .dSYM bundles in ${dsym_folder}"
    fi
fi

if [[ -n "$missing_dsyms" ]]; then
    # An archive is meant to have dSYMs, so there their absence is a problem.
    severity="note"
    [[ "${ACTION:-}" == install ]] && severity="warning"
    echo "${severity}: ${missing_dsyms}; skipping PostHog debug symbol upload"
    exit 0
fi

# The release must be the one PostHog's iOS SDK stamps on every event: the
# bundle identifier ($app_namespace), CFBundleShortVersionString ($app_version)
# and CFBundleVersion ($app_build). The Info.plist takes both versions from
# these build settings. Without the flags posthog-cli would read the dSYM's own
# Info.plist, whose bundle identifier is not the app's. A setting with no value
# leaves its flag out.
#
# The build number often will not match a shipped app. build_and_upload.sh exports
# with manageAppVersionAndBuildNumber, so the app can be renumbered after this
# phase has uploaded. That breaks only the link from an event to this release.
# Function names still resolve, because PostHog finds a dSYM by the binary's UUID
# and the export does not relink the binary.
release_flags=()
[[ -n "${DWARF_DSYM_FILE_NAME:-}" ]] && release_flags+=(--main-dsym "$DWARF_DSYM_FILE_NAME")
[[ -n "${PRODUCT_BUNDLE_IDENTIFIER:-}" ]] && release_flags+=(--release-name "$PRODUCT_BUNDLE_IDENTIFIER")
[[ -n "${MARKETING_VERSION:-}" ]] && release_flags+=(--release-version "$MARKETING_VERSION")
[[ -n "${CURRENT_PROJECT_VERSION:-}" ]] && release_flags+=(--build "$CURRENT_PROJECT_VERSION")

# stderr is captured so the failure rides on the one `warning:` line Xcode shows.
{
    upload_error=$("$posthog_cli" dsym upload --directory "$dsym_folder" --include-source "${release_flags[@]}" 2>&1 >&3 3>&-)
    upload_status=$?
} 3>&1

if (( upload_status != 0 )); then
    echo "warning: posthog-cli dsym upload failed - ${upload_error//$'\n'/ }"
    exit 0
fi

echo "note: uploaded debug symbols to PostHog (project ${POSTHOG_CLI_PROJECT_ID})"
exit 0
