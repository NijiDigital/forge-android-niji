#!/bin/sh
# Starts a Codemagic workflow on the current branch and waits for it: the GitLab job ends
# with the build's result, so a failing build still blocks the merge request.
#
# The job only makes HTTP calls, with curl alone (no jq: it fits a bare shell runner): no
# Gradle, the heavy work runs on Codemagic.
# The merge request context is passed to the build as environment variables, under the
# GitLab names, so the forge scripts (Sonar decoration) work unchanged on Codemagic.
#
# Usage:
#   forge/scripts/codemagic-run.sh            # start the build and wait for it (script)
#   forge/scripts/codemagic-run.sh --cancel   # cancel it if the job did not succeed
#                                             # (after_script: also runs on a cancelled job)
#
# The build id is kept in .codemagic-build-id (project root) between the two calls. --cancel
# is what stops the build when GitLab cancels the job (new commit, or a failed lint job with
# `workflow: auto_cancel: on_job_failure: all`): the runner may kill the script before its
# signal trap runs, after_script still runs.
#
# Settings:
#   CM_API_TOKEN               Codemagic API token, masked CI/CD variable (required)
#   FORGE_CODEMAGIC_APP_ID     Codemagic application id (required)
#   FORGE_CODEMAGIC_WORKFLOW   workflow id in codemagic.yaml (required to start)
#   FORGE_CODEMAGIC_POLL       seconds between two status checks (default: 30)
#
# API reference: https://docs.codemagic.io/rest-api/builds/
set -eu

: "${CM_API_TOKEN:?CM_API_TOKEN is required (masked CI/CD variable)}"
: "${FORGE_CODEMAGIC_APP_ID:?FORGE_CODEMAGIC_APP_ID is required}"

API="https://codemagic.io/api/v3"
POLL="${FORGE_CODEMAGIC_POLL:-30}"
# script and after_script both start in the project directory. Not CI_PROJECT_DIR: a shell
# runner can give it relative to its builds root, which breaks once inside the project.
ID_FILE="$(pwd)/.codemagic-build-id"

log() {
    printf '[forge] %s\n' "$*" >&2
}

cm() {
    curl -fsS --retry 3 -H "x-auth-token: $CM_API_TOKEN" -H "Content-Type: application/json" "$@"
}

if [ "${1:-}" = --cancel ]; then
    # CI_JOB_STATUS is set in after_script: success, failed or canceled.
    [ "${CI_JOB_STATUS:-}" != success ] || exit 0
    [ -s "$ID_FILE" ] || exit 0
    BUILD_ID="$(cat "$ID_FILE")"
    log "job ${CI_JOB_STATUS:-stopped}: cancelling Codemagic build $BUILD_ID"
    # 409 when the build already ended: nothing to cancel.
    cm -X POST "$API/builds/$BUILD_ID/cancel" >/dev/null 2>&1 || true
    exit 0
fi

: "${FORGE_CODEMAGIC_WORKFLOW:?FORGE_CODEMAGIC_WORKFLOW is required}"
BRANCH="${CI_MERGE_REQUEST_SOURCE_BRANCH_NAME:-${CI_COMMIT_REF_NAME:?no branch to build}}"

# JSON string: escapes backslashes and double quotes (a git ref may hold a double quote).
json() {
    printf '"%s"' "$(printf '%s' "$1" | sed 's/\\/\\\\/g; s/"/\\"/g')"
}

# First value of a string field in a JSON response: "<field>": "<value>".
json_field() {
    tr -d '\n' | grep -o "\"$1\" *: *\"[^\"]*\"" | head -n 1 | sed 's/.*: *"\(.*\)"/\1/'
}

# The build runs the branch head: the variables below give it the merge request context.
BODY="{\"workflow_id\":$(json "$FORGE_CODEMAGIC_WORKFLOW"),\"branch\":$(json "$BRANCH"),\
\"labels\":[\"gitlab-mr\"],\"environment\":{\"variables\":{\
\"CI_MERGE_REQUEST_IID\":$(json "${CI_MERGE_REQUEST_IID:-}"),\
\"CI_MERGE_REQUEST_SOURCE_BRANCH_NAME\":$(json "${CI_MERGE_REQUEST_SOURCE_BRANCH_NAME:-}"),\
\"CI_MERGE_REQUEST_TARGET_BRANCH_NAME\":$(json "${CI_MERGE_REQUEST_TARGET_BRANCH_NAME:-}"),\
\"FORGE_GITLAB_PIPELINE_URL\":$(json "${CI_PIPELINE_URL:-}")}}}"

# The start response holds only the new build: its single "id" is the build id.
BUILD_ID="$(cm -X POST "$API/apps/$FORGE_CODEMAGIC_APP_ID/builds" -d "$BODY" | json_field id)"
[ -n "$BUILD_ID" ] || {
    log "Codemagic returned no build id"
    exit 1
}
log "Codemagic build $BUILD_ID: https://codemagic.io/app/$FORGE_CODEMAGIC_APP_ID/build/$BUILD_ID"
# For --cancel, run from after_script.
# Not fatal: the build is already running, waiting for it matters more than --cancel.
printf '%s\n' "$BUILD_ID" >"$ID_FILE" \
    || log "cannot write $ID_FILE: the build will not be cancelled with the job"

# Best effort when the runner signals the script first; after_script (--cancel) is the
# reliable path.
cancel() {
    log "job stopped: cancelling Codemagic build $BUILD_ID"
    cm -X POST "$API/builds/$BUILD_ID/cancel" >/dev/null 2>&1 || true
    exit 1
}
trap cancel INT TERM

LAST=""
while :; do
    sleep "$POLL" &
    wait $! # interruptible by the trap, unlike a foreground sleep
    # The build is only accepted at first: GET may answer 404 for a short while.
    STATUS="$(cm "$API/builds/$BUILD_ID" 2>/dev/null | json_field status || true)"
    [ -n "$STATUS" ] || continue
    [ "$STATUS" = "$LAST" ] || log "status: $STATUS"
    LAST="$STATUS"
    case "$STATUS" in
        finished) exit 0 ;;
        failed | canceled | timeout | skipped)
            log "Codemagic build ended as $STATUS"
            exit 1
            ;;
    esac
done
