#!/bin/zsh
#
# test-upload-dsyms-posthog.sh
#
# Black-box regression test for scripts/upload-dsyms-posthog.sh — the script
# the "Upload Debug Symbols to PostHog" build phase runs (#1165).
#
# Only an archive or a Release build uploads; any other build prints a `note:`
# and never calls the CLI, even with a dSYM present. When something goes wrong
# (no posthog-cli, no API key, a rejected or skipped upload, no app dSYM) an
# archive prints an `error:` and exits 1, unless .posthog-dsym-optional is in the repo root. A
# Release build prints a `warning:`, or a `note:` when there is no dSYM (#1206),
# and exits 0. The stub posthog-cli records its argv and whether
# the API key reached it, never the key itself. Its log lines are copied from
# posthog-cli 0.18.12.
#
# HOME is always a throwaway directory so a developer's real
# ~/.posthog-cli.env cannot decide the outcome of any case. SRCROOT is one too,
# for the same reason and .posthog-dsym-optional.
#
# Run directly:
#   zsh scripts/tests/test-upload-dsyms-posthog.sh

set -uo pipefail

SCRIPT_DIR="${0:A:h}"
REPO_ROOT="${SCRIPT_DIR:h:h}"
REAL_SCRIPT="${REPO_ROOT}/scripts/upload-dsyms-posthog.sh"

if [[ ! -f "$REAL_SCRIPT" ]]; then
    echo "Cannot find scripts/upload-dsyms-posthog.sh at $REAL_SCRIPT" >&2
    exit 2
fi

source "${REPO_ROOT}/scripts/tests/harness.zsh"

FIXTURE=$(mktemp -d)
trap 'rm -rf "$FIXTURE"' EXIT

DSYM_DIR="$FIXTURE/dsyms"
mkdir -p "$DSYM_DIR/WXYC.app.dSYM/Contents/Resources/DWARF"

# What posthog-cli logs to stderr. It exits 0 after every one of these.
CLI_COMPLETE=" INFO posthog_cli::dsym::upload: dSYM upload complete"
CLI_ALREADY_PRESENT=" INFO posthog_cli::api::symbol_sets: Upload summary: 0 chunk(s) uploaded, 1 skipped (1 already present, 0 too large)"
CLI_UNREADABLE=" WARN posthog_cli::dsym::upload: Failed to process dSYM /dsyms/WXYC.app.dSYM: dwarfdump failed: error: no such file"
CLI_NOTHING=" INFO posthog_cli::dsym::upload: No dSYMs to upload"
CLI_TOO_LARGE=" WARN posthog_cli::api::symbol_sets: Skipping symbol set with id: E05A7B1B, file too large"

# The build settings the release flags come from, as Xcode exports them.
RELEASE_ENV=(
    "DWARF_DSYM_FILE_NAME=WXYC.app.dSYM"
    "PRODUCT_BUNDLE_IDENTIFIER=org.wxyc.iphoneapp"
    "MARKETING_VERSION=3.2.2"
    "CURRENT_PROJECT_VERSION=7"
)

# Stub posthog-cli. Records argv, the project ID, and whether the key reached
# it (and whether it equals $EXPECTED_KEY) without ever writing the key out.
make_stub() {
    local stub_dir="${1:-$CASE_BIN}"
    mkdir -p "$stub_dir"
    cat > "$stub_dir/posthog-cli" <<'STUB'
#!/bin/sh
{
    echo "argv: $*"
    echo "POSTHOG_CLI_PROJECT_ID=${POSTHOG_CLI_PROJECT_ID:-}"
    echo "RUST_LOG=${RUST_LOG:-}"
    echo "NO_COLOR=${NO_COLOR:-}"
    if [ -z "${POSTHOG_CLI_API_KEY:-}" ]; then
        echo "key: absent"
    elif [ "${POSTHOG_CLI_API_KEY}" = "${EXPECTED_KEY:-}" ]; then
        echo "key: expected"
    else
        echo "key: other"
    fi
} >> "$STUB_LOG"
if [ -n "${STUB_FAIL:-}" ]; then
    echo "upload rejected" >&2
    exit 1
fi
printf '%s\n' "$STUB_OUTPUT" >&2
exit 0
STUB
    chmod +x "$stub_dir/posthog-cli"
}

new_case() {
    local name="$1"
    CASE_HOME="$FIXTURE/$name/home"
    CASE_BIN="$FIXTURE/$name/bin"
    CASE_ROOT="$FIXTURE/$name/root"
    mkdir -p "$CASE_HOME" "$CASE_BIN" "$CASE_ROOT"
    STUB_LOG="$FIXTURE/$name/stub.log"
    : > "$STUB_LOG"
    STUB_FAIL=""
    STUB_OUTPUT="$CLI_COMPLETE"
    CASE_SEARCH_DIRS=""
    CASE_KEY=""
    EXPECTED_KEY="env-key"
    CASE_ACTION="build"
    CASE_CONFIGURATION="Release"
    CASE_BUILD_ENV=("DWARF_DSYM_FOLDER_PATH=$DSYM_DIR" "${RELEASE_ENV[@]}")
}

write_env_file() {
    print -r -- "POSTHOG_CLI_API_KEY=$1" > "$CASE_HOME/.posthog-cli.env"
}

# PATH is narrowed and POSTHOG_CLI_SEARCH_DIRS emptied so a real posthog-cli in
# /opt/homebrew/bin or /usr/local/bin cannot satisfy a "not installed" case.
run_script() {
    local -a key=()
    [[ -n "$CASE_KEY" ]] && key=("POSTHOG_CLI_API_KEY=$CASE_KEY")
    env -i \
        PATH="$CASE_BIN:/usr/bin:/bin:/usr/sbin:/sbin" \
        HOME="$CASE_HOME" \
        SRCROOT="$CASE_ROOT" \
        POSTHOG_CLI_SEARCH_DIRS="$CASE_SEARCH_DIRS" \
        STUB_LOG="$STUB_LOG" \
        STUB_FAIL="$STUB_FAIL" \
        STUB_OUTPUT="$STUB_OUTPUT" \
        EXPECTED_KEY="$EXPECTED_KEY" \
        ACTION="$CASE_ACTION" \
        CONFIGURATION="$CASE_CONFIGURATION" \
        "${key[@]}" "${CASE_BUILD_ENV[@]}" \
        /bin/zsh "$REAL_SCRIPT" 2>&1
}

# =========================================================================
new_case "cli-missing"
CASE_KEY="env-key"
OUT=$(run_script); RC=$?
expect_exit "a missing posthog-cli exits 0" "$RC" "0" "$OUT"
expect_contains "a missing posthog-cli warns" "$OUT" "warning: posthog-cli not found"
expect_contains "the warning names the install command" "$OUT" "brew install posthog/tap/posthog-cli"
expect_eq "a missing posthog-cli calls nothing" "$(<"$STUB_LOG")" ""

new_case "cli-in-search-dir"
CASE_KEY="env-key"
make_stub "$FIXTURE/cli-in-search-dir/brew-bin"
CASE_SEARCH_DIRS="$FIXTURE/cli-in-search-dir/brew-bin"
OUT=$(run_script); RC=$?
expect_exit "a posthog-cli outside PATH but in the search dirs exits 0" "$RC" "0" "$OUT"
expect_contains "it is found and called" "$(<"$STUB_LOG")" "argv: dsym upload"

# An npm install of posthog-cli is a script whose interpreter, node, sits beside
# it in a folder that a build under Xcode.app does not have on PATH. The folder
# goes last, so nothing in it replaces a system tool the CLI runs.
new_case "cli-needs-interpreter-beside-it"
CASE_KEY="env-key"
CASE_SEARCH_DIRS="$FIXTURE/cli-needs-interpreter-beside-it/brew-bin"
make_stub "$CASE_SEARCH_DIRS"
printf '#!/bin/sh\necho "PATH=$PATH" >> "$STUB_LOG"\nexec /bin/sh "$@"\n' > "$CASE_SEARCH_DIRS/stub-node"
chmod +x "$CASE_SEARCH_DIRS/stub-node"
sed -i '' '1s|.*|#!/usr/bin/env stub-node|' "$CASE_SEARCH_DIRS/posthog-cli"
OUT=$(run_script); RC=$?
expect_exit "a posthog-cli whose interpreter is beside it exits 0" "$RC" "0" "$OUT"
expect_eq "it uploads" "$OUT" "note: uploaded debug symbols to PostHog (project 134292)"
expect_contains "its folder comes last on PATH" "$(<"$STUB_LOG")" "PATH=$CASE_BIN:/usr/bin:/bin:/usr/sbin:/sbin:$CASE_SEARCH_DIRS"$'\n'

new_case "no-key-no-file"
make_stub
OUT=$(run_script); RC=$?
expect_exit "no API key exits 0" "$RC" "0" "$OUT"
expect_contains "no API key warns" "$OUT" "warning:"
expect_contains "the warning names the credential file" "$OUT" "~/.posthog-cli.env"
expect_eq "no API key calls nothing" "$(<"$STUB_LOG")" ""

new_case "key-only-in-file"
make_stub
write_env_file "env-key"
OUT=$(run_script); RC=$?
expect_exit "a key in the env file exits 0" "$RC" "0" "$OUT"
expect_contains "the key is loaded from the env file" "$(<"$STUB_LOG")" "key: expected"
expect_not_contains "the key is never echoed" "$OUT" "env-key"

new_case "env-key-wins"
make_stub
CASE_KEY="env-key"
write_env_file "file-key"
OUT=$(run_script); RC=$?
expect_exit "a key in both places exits 0" "$RC" "0" "$OUT"
expect_contains "the environment key beats the env file's" "$(<"$STUB_LOG")" "key: expected"

new_case "upload-shape"
make_stub
CASE_KEY="env-key"
OUT=$(run_script); RC=$?
expect_contains "upload argv is exactly the directory, the source flag and the release" "$(<"$STUB_LOG")" "argv: dsym upload --directory $DSYM_DIR --include-source --main-dsym WXYC.app.dSYM --release-name org.wxyc.iphoneapp --release-version 3.2.2 --build 7"$'\n'
expect_contains "the project ID is exported" "$(<"$STUB_LOG")" "POSTHOG_CLI_PROJECT_ID=134292"

# An empty value would name a release that no event carries, so the flag is
# left out instead.
for setting flag in \
    DWARF_DSYM_FILE_NAME --main-dsym \
    PRODUCT_BUNDLE_IDENTIFIER --release-name \
    MARKETING_VERSION --release-version \
    CURRENT_PROJECT_VERSION --build; do
    new_case "no-$setting"
    make_stub
    CASE_KEY="env-key"
    CASE_BUILD_ENV=("${(@)CASE_BUILD_ENV:#${setting}=*}" "${setting}=")
    OUT=$(run_script); RC=$?
    expect_exit "an empty $setting exits 0" "$RC" "0" "$OUT"
    expect_contains "an empty $setting still uploads" "$(<"$STUB_LOG")" "argv: dsym upload --directory $DSYM_DIR"
    expect_not_contains "an empty $setting leaves out $flag" "$(<"$STUB_LOG")" " $flag"
done

# The app target makes a dSYM in every configuration, and all but Debug carry
# the release's bundle identifier and version. A local build must not upload
# under a release's name. An archive (ACTION=install) uploads whatever its
# configuration.
for action configuration uploads in \
    build Debug no \
    build "Debug TestFlight" no \
    build TestFlight no \
    build "Release (Active Arch)" no \
    build "" no \
    "" "" no \
    build Release yes \
    install Release yes \
    install TestFlight yes; do
    new_case "gate-$action-$configuration"
    make_stub
    CASE_KEY="env-key"
    CASE_ACTION="$action"
    CASE_CONFIGURATION="$configuration"
    OUT=$(run_script); RC=$?
    label="ACTION='$action' CONFIGURATION='$configuration'"
    expect_exit "$label exits 0" "$RC" "0" "$OUT"
    if [[ "$uploads" == yes ]]; then
        expect_contains "$label uploads" "$(<"$STUB_LOG")" "argv: dsym upload"
    else
        expect_eq "$label calls nothing" "$(<"$STUB_LOG")" ""
        expect_contains "$label prints a skip note" "$OUT" "note: not an archive or a Release build"
        expect_not_contains "$label does not warn" "$OUT" "warning:"
    fi
done

new_case "gate-without-cli-or-key"
CASE_CONFIGURATION="Debug"
OUT=$(run_script); RC=$?
expect_exit "a Debug build with no posthog-cli exits 0" "$RC" "0" "$OUT"
expect_not_contains "a Debug build with no posthog-cli does not warn" "$OUT" "warning:"

# posthog-cli exits 0 when it finds nothing to upload, so without the guard
# these cases would report an upload that never happened.
# A widget's dSYM must not stand in for the app's.
mkdir -p "$FIXTURE/no-dsyms" "$FIXTURE/widget-only/NowPlayingWidget.appex.dSYM"
for name folder in \
    unset "" \
    empty "DWARF_DSYM_FOLDER_PATH=" \
    no-bundles "DWARF_DSYM_FOLDER_PATH=$FIXTURE/no-dsyms" \
    widget-only "DWARF_DSYM_FOLDER_PATH=$FIXTURE/widget-only" \
    missing "DWARF_DSYM_FOLDER_PATH=$FIXTURE/no-such-folder"; do
    for action prefix code in build note: 0 install error: 1; do
        new_case "dsyms-$name-$action"
        make_stub
        CASE_KEY="env-key"
        CASE_ACTION="$action"
        CASE_BUILD_ENV=(${folder:+"$folder"} "${RELEASE_ENV[@]}")
        OUT=$(run_script); RC=$?
        label="ACTION=$action with a dSYM folder that is $name"
        expect_exit "$label exits $code" "$RC" "$code" "$OUT"
        expect_contains "$label prints a $prefix line" "$(print -r -- "$OUT" | grep "^$prefix")" "no PostHog debug symbol upload"
        expect_eq "$label prints nothing else" "$(print -r -- "$OUT" | grep -c .)" "1"
        expect_eq "$label calls nothing" "$(<"$STUB_LOG")" ""
    done
done

new_case "upload-fails"
make_stub
CASE_KEY="env-key"
STUB_FAIL=1
OUT=$(run_script); RC=$?
expect_exit "a rejected upload exits 0" "$RC" "0" "$OUT"
expect_contains "the warning line carries the CLI's stderr" "$(print -r -- "$OUT" | grep '^warning:')" "upload rejected"

# posthog-cli also exits 0 when it skips a dSYM, so its log decides. A symbol set
# PostHog already has counts as uploaded, because archiving the same build twice
# is normal. A log that never reports a finished upload does not count.
for name output reason in \
    complete "$CLI_COMPLETE" "" \
    already-present "$CLI_ALREADY_PRESENT"$'\n'"$CLI_COMPLETE" "" \
    unreadable "$CLI_UNREADABLE"$'\n\n'"$CLI_NOTHING" "Failed to process dSYM" \
    one-unreadable "$CLI_UNREADABLE"$'\n\n'"$CLI_COMPLETE" "Failed to process dSYM" \
    too-large "$CLI_TOO_LARGE"$'\n'"$CLI_COMPLETE" "Skipping symbol set" \
    unfinished "$CLI_NOTHING" "No dSYMs to upload" \
    silent "" "dSYM upload complete"; do
    for action prefix code in build warning: 0 install error: 1; do
        new_case "log-$name-$action"
        make_stub
        CASE_KEY="env-key"
        CASE_ACTION="$action"
        STUB_OUTPUT="$output"
        OUT=$(run_script); RC=$?
        label="ACTION=$action with a posthog-cli log that is $name"
        if [[ -z "$reason" ]]; then
            expect_exit "$label exits 0" "$RC" "0" "$OUT"
            expect_eq "$label reports the upload and nothing else" "$OUT" "note: uploaded debug symbols to PostHog (project 134292)"
        else
            expect_exit "$label exits $code" "$RC" "$code" "$OUT"
            expect_contains "$label gives the reason on a $prefix line" "$(print -r -- "$OUT" | grep "^$prefix")" "$reason"
            expect_eq "$label prints nothing else" "$(print -r -- "$OUT" | wc -l | tr -d ' ')" "1"
        fi
    done
done

# RUST_LOG=warn hides the line that proves the upload.
new_case "quiet-log-level"
make_stub
CASE_KEY="env-key"
CASE_BUILD_ENV+=("RUST_LOG=warn")
OUT=$(run_script); RC=$?
expect_contains "posthog-cli logs at info whatever RUST_LOG says" "$(<"$STUB_LOG")" "RUST_LOG=info"
expect_contains "posthog-cli logs without color codes" "$(<"$STUB_LOG")" "NO_COLOR=1"

# An archive is what reaches users, so there each of these stops the build. The
# one line must carry the reason and the way out, because it is all Xcode's issue
# navigator shows. With the marker file in the repo root the same archive passes,
# and says why.
for problem reason in \
    no-cli "posthog-cli not found" \
    no-key "POSTHOG_CLI_API_KEY" \
    rejected "upload rejected" \
    skipped "Failed to process dSYM" \
    no-dsym "no .dSYM bundles" \
    no-app-dsym "WXYC.app.dSYM"; do
    for marker prefix code in absent error: 1 present warning: 0; do
        new_case "archive-$problem-$marker"
        CASE_ACTION="install"
        CASE_KEY="env-key"
        [[ "$problem" == no-cli ]] || make_stub
        [[ "$problem" == no-key ]] && CASE_KEY=""
        [[ "$problem" == rejected ]] && STUB_FAIL=1
        [[ "$problem" == skipped ]] && STUB_OUTPUT="$CLI_UNREADABLE"$'\n\n'"$CLI_NOTHING"
        [[ "$problem" == no-app-dsym ]] && CASE_BUILD_ENV=("DWARF_DSYM_FOLDER_PATH=$FIXTURE/widget-only" "${RELEASE_ENV[@]}")
        [[ "$problem" == no-dsym ]] && CASE_BUILD_ENV=("DWARF_DSYM_FOLDER_PATH=$FIXTURE/no-dsyms" "${RELEASE_ENV[@]}")
        [[ "$marker" == present ]] && touch "$CASE_ROOT/.posthog-dsym-optional"
        OUT=$(run_script); RC=$?
        label="an archive ($problem, marker $marker)"
        line="$(print -r -- "$OUT" | grep "^$prefix")"
        expect_exit "$label exits $code" "$RC" "$code" "$OUT"
        expect_contains "$label prints its reason on a $prefix line" "$line" "$reason"
        expect_contains "$label names the marker file" "$line" ".posthog-dsym-optional"
    done
done

new_case "release-build-with-marker"
touch "$CASE_ROOT/.posthog-dsym-optional"
OUT=$(run_script); RC=$?
expect_exit "a Release build exits 0 with or without the marker" "$RC" "0" "$OUT"
expect_not_contains "a Release build does not credit the marker" "$OUT" ".posthog-dsym-optional"

summarize
