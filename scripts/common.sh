#!/bin/sh
# Shared helpers for the Android forge scripts.
#
# Sourced by the other scripts, which set SCRIPT_DIR to their own folder first:
#
#   SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
#   . "$SCRIPT_DIR/common.sh"
#
# The forge is expected at <project>/forge/ (submodule or plain folder).

: "${SCRIPT_DIR:?SCRIPT_DIR must be set before sourcing common.sh}"

FORGE_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
PROJECT_DIR="${CI_PROJECT_DIR:-$(cd "$FORGE_DIR/.." && pwd)}"
FORGE_LINT_BUILD="$FORGE_DIR/scripts/lint-build"

forge_log() {
    printf '[forge] %s\n' "$*" >&2
}

forge_die() {
    printf '[forge] error: %s\n' "$*" >&2
    exit 1
}

# Prints the physical path of a new, empty temporary directory, or fails.
#
# Always use it as:
#   TMP="$(forge_tmpdir)" || forge_die "cannot create a temporary directory"
#   trap 'rm -rf "$TMP"' EXIT
#
# Never `$(cd "$(mktemp -d)" && pwd -P)`: when mktemp fails, `cd ""` keeps the current
# directory, and the cleanup trap then deletes the repository.
forge_tmpdir() {
    _forge_tmp="$(mktemp -d)" || return 1
    [ -n "$_forge_tmp" ] && [ -d "$_forge_tmp" ] || return 1
    # A fresh mktemp directory is empty: anything else is not ours to delete later.
    [ -z "$(ls -A "$_forge_tmp")" ] || return 1
    (cd "$_forge_tmp" && pwd -P)
}

# Runs ./gradlew from the project root. On CI, every invocation runs without a daemon (a
# job is a single Gradle run), with the build cache, whatever the project's
# gradle.properties says, and with a bounded number of workers
# (FORGE_GRADLE_MAX_WORKERS, default 2): a shared runner has little memory, and parallel
# Kotlin/KSP compilations plus test JVMs can exhaust it and stall the job until timeout.
forge_gradle() {
    if [ -n "${CI:-}" ]; then
        set -- "$@" --no-daemon --build-cache --max-workers="${FORGE_GRADLE_MAX_WORKERS:-2}"
    fi
    "$PROJECT_DIR/gradlew" --console=plain "$@"
}

# SonarQube arguments. A merge request uses the pull request parameters, and never
# sonar.branch.name: it would turn the analysis into one of the target branch and overwrite
# it. Outside a merge request, FORGE_SONAR_BRANCH names the analysed branch (scheduled
# analyses); without it, Sonar analyses the project's main branch.
#
# In a merge request, the analysis waits for the quality gate and fails when it fails
# (sonar.qualitygate.wait): otherwise the sonar task succeeds as soon as the report is
# uploaded, and a MR adding issues goes through. FORGE_SONAR_QUALITYGATE_WAIT=false keeps
# the gate informative.
FORGE_SONAR_ARGS=""
if [ -z "${CI_MERGE_REQUEST_IID:-}" ] && [ -n "${FORGE_SONAR_BRANCH:-}" ]; then
    FORGE_SONAR_ARGS="-Dsonar.branch.name=${FORGE_SONAR_BRANCH}"
fi
if [ -n "${CI_MERGE_REQUEST_IID:-}" ]; then
    FORGE_SONAR_ARGS="-Dsonar.pullrequest.key=${CI_MERGE_REQUEST_IID}"
    FORGE_SONAR_ARGS="$FORGE_SONAR_ARGS -Dsonar.pullrequest.branch=${CI_MERGE_REQUEST_SOURCE_BRANCH_NAME:-}"
    FORGE_SONAR_ARGS="$FORGE_SONAR_ARGS -Dsonar.pullrequest.base=${CI_MERGE_REQUEST_TARGET_BRANCH_NAME:-}"
    if [ "${FORGE_SONAR_QUALITYGATE_WAIT:-true}" = "true" ]; then
        FORGE_SONAR_ARGS="$FORGE_SONAR_ARGS -Dsonar.qualitygate.wait=true"
    fi
fi

# Runs a task of the standalone lint build (ktlint, detekt) on a source tree.
#   forge_lint_gradle <input tree> <build dir> <log file> <task>
# Exits with Gradle's status; the output goes to the log file only.
forge_lint_gradle() {
    "$PROJECT_DIR/gradlew" -p "$FORGE_LINT_BUILD" \
        --project-cache-dir "$PROJECT_DIR/.gradle/forge-lint" \
        --console=plain -PlintBuildDir="$2" -PlintInput="$1" "$4" >"$3" 2>&1
}

# Prints the findings of a lint log as "<path relative to the tree>:<line>:<col> <message>".
#   forge_findings <input tree> <log file>
forge_findings() {
    sed "s/$(printf '\033')\[[0-9;]*m//g" "$2" \
        | sed -n "s#^$1/##p" \
        | grep -E '\.kts?:[0-9]+:[0-9]+:? ' || true
}

# Added, copied, modified or renamed Kotlin files, one per line, in the --name-status format
# of git diff. The arguments select the revisions (--cached, or <base> HEAD).
# Same options as the GitLab template (.forge_ratchet): non-ASCII paths are printed as is,
# and renames are detected whatever the number of files.
forge_kotlin_changes() {
    git -c core.quotePath=false diff --name-status -M -l0 --diff-filter=ACMR "$@" \
        -- '*.kt' '*.kts'
}

# Current paths of a forge_kotlin_changes list ($1).
forge_changed_paths() {
    printf '%s\n' "$1" | awk -F'\t' 'NF { print $NF }'
}

# Path of a file ($2) in the base revision: its old path when the list ($1) has it renamed.
forge_base_path() {
    printf '%s\n' "$1" | awk -F'\t' -v f="$2" '
        $1 ~ /^R/ && $3 == f { old = $2 }
        END { print (old != "" ? old : f) }'
}
