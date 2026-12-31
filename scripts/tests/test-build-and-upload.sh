#!/bin/zsh
#
# test-build-and-upload.sh
#
# Black-box regression test for how build_and_upload.sh handles a failed archive
# and which build output it shows (#1167). The script filters xcodebuild's
# output, so a dSYM upload that stops the archive must still show its reason, and
# its warnings must not be filtered away.
#
# xcodebuild is stubbed and HOME is a throwaway directory, so nothing is built,
# exported or uploaded.
#
# Run directly:
#   zsh scripts/tests/test-build-and-upload.sh

set -uo pipefail

SCRIPT_DIR="${0:A:h}"
REPO_ROOT="${SCRIPT_DIR:h:h}"
source "${REPO_ROOT}/scripts/tests/harness.zsh"

FIXTURE=$(mktemp -d)
trap 'rm -rf "$FIXTURE"' EXIT
mkdir -p "$FIXTURE/bin"

cat > "$FIXTURE/bin/xcodebuild" <<'STUB'
#!/bin/sh
echo "$1" >> "$STUB_LOG"
[ "$1" = archive ] || exit 0
printf '%s\n' "$STUB_OUTPUT"
if [ "$STUB_CREATES_ARCHIVE" = yes ]; then
    while [ $# -gt 0 ]; do
        if [ "$1" = -archivePath ]; then mkdir -p "$2/Products/Applications/WXYC.app"; fi
        shift
    done
fi
exit "$STUB_EXIT"
STUB
chmod +x "$FIXTURE/bin/xcodebuild"

# run_case <name> <xcodebuild exit> <creates an archive: yes|no> <xcodebuild output>
# Export credentials are set, so an export would be attempted if the script went on.
run_case() {
    STUB_LOG="$FIXTURE/$1.log"
    mkdir -p "$FIXTURE/$1/.appstoreconnect/private_keys"
    touch "$FIXTURE/$1/.appstoreconnect/private_keys/AuthKey_key.p8"
    OUT=$(env -i PATH="$FIXTURE/bin:/usr/bin:/bin:/usr/sbin:/sbin" HOME="$FIXTURE/$1" \
        ASC_KEY_ID=key ASC_ISSUER_ID=issuer \
        STUB_LOG="$STUB_LOG" STUB_EXIT="$2" STUB_CREATES_ARCHIVE="$3" STUB_OUTPUT="$4" \
        /bin/zsh "$REPO_ROOT/build_and_upload.sh" ${5:-} 2>&1)
    RC=$?
}

REASON="error: posthog-cli not found"
for creates in no yes; do
    run_case "failed-archive-$creates" 65 "$creates" "$REASON"
    expect_exit "a failed archive exits 1 (archive on disk: $creates)" "$RC" "1" "$OUT"
    expect_contains "its reason is shown (archive on disk: $creates)" "$OUT" "$REASON"
    expect_not_contains "nothing is exported (archive on disk: $creates)" "$(<"$STUB_LOG")" "-exportArchive"
done

run_case "good-archive" 0 yes $'warning: posthog-cli dsym upload failed - rejected\n/src/Player.swift:3:5: warning: unused variable' --archive-only
expect_exit "a good archive exits 0" "$RC" "0" "$OUT"
expect_contains "a build phase's warning is shown" "$OUT" "warning: posthog-cli dsym upload failed - rejected"
expect_not_contains "a compiler warning stays hidden" "$OUT" "unused variable"

summarize
