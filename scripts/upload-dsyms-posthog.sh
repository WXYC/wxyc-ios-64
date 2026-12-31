#!/bin/zsh
#
# upload-dsyms-posthog.sh
#
# Uploads the dSYMs this build produced to PostHog (project 134292, WXYC iOS),
# which symbolicates exception stacks server-side. Run by the "Upload Debug
# Symbols to PostHog" build phase on the WXYC target, on every build. Only an
# archive or a Release build uploads; any other build prints a `note:`.
#
# This is the only upload, and a release without its symbols reports crashes
# without function names. So a missed upload (no dSYM, no posthog-cli, no key, a
# rejected upload) stops an archive with an `error:`. A Release build that is not
# an archive reaches nobody, so there it is a `warning:`, or a `note:` when there
# is no dSYM, and the build continues.
#
# To archive anyway, say during a PostHog outage, create .posthog-dsym-optional
# in the repo root. It turns the error into a warning that names the file. It is
# a file because an archive started from Xcode.app inherits no shell variables,
# and it is gitignored because a committed copy would turn the check off for
# everyone. Delete it afterwards.
#
# Environment:
#   ACTION, CONFIGURATION    supplied by Xcode; decide whether this build uploads.
#                            ACTION is `install` for an archive
#   SRCROOT                  supplied by Xcode; the repo root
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

readonly OPT_OUT_MARKER="${SRCROOT:-${0:A:h:h}}/.posthog-dsym-optional"

# Ends the script for a missed upload: exit 1 for an archive, 0 otherwise.
# $1 is the reason; $2 is the prefix a build that continues prints it with. It
# stays on one line because that is all Xcode's issue navigator shows.
missed_upload() {
    if [[ "${ACTION:-}" != install ]]; then
        echo "$2: $1"
        exit 0
    fi
    if [[ -f "$OPT_OUT_MARKER" ]]; then
        echo "warning: $1. The archive continues because ${OPT_OUT_MARKER} exists; delete it to restore the check"
        exit 0
    fi
    echo "error: $1. This archive would report crashes without function names. To archive anyway, create ${OPT_OUT_MARKER}"
    exit 1
}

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
    missed_upload "posthog-cli not found; install with: brew install posthog/tap/posthog-cli" warning
fi

if [[ -z "${POSTHOG_CLI_API_KEY:-}" ]]; then
    missed_upload "no POSTHOG_CLI_API_KEY; put POSTHOG_CLI_API_KEY=... in ~/.posthog-cli.env" warning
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
    missed_upload "${missing_dsyms}; no PostHog debug symbol upload" note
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

# stderr is captured so the failure rides on the one line Xcode shows.
{
    upload_error=$("$posthog_cli" dsym upload --directory "$dsym_folder" --include-source "${release_flags[@]}" 2>&1 >&3 3>&-)
    upload_status=$?
} 3>&1

if (( upload_status != 0 )); then
    missed_upload "posthog-cli dsym upload failed - ${upload_error//$'\n'/ }" warning
fi

echo "note: uploaded debug symbols to PostHog (project ${POSTHOG_CLI_PROJECT_ID})"
exit 0
