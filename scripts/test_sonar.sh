#!/bin/sh
# Runs the unit tests, the coverage and the SonarQube analysis in a single Gradle
# invocation, after a MobSFScan security scan whose findings Sonar imports as external
# issues.
#
# Kover produces the coverage from the test run, so the tests are not executed twice and no
# artifact has to be passed between jobs — the forge keeps none.
#
# Settings:
#   FORGE_TEST_SONAR_TASKS  Gradle tasks (default: "test koverXmlReportSonarCoverage sonar")
#   FORGE_GRADLE_ARGS       extra Gradle arguments (optional)
#   FORGE_MOBSFSCAN         "false" to skip the MobSFScan scan (default: true)
#   FORGE_MOBSFSCAN_VENV    venv of mobsfscan on CI (default: ~/.cache/forge-mobsfscan)
set -eu

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$SCRIPT_DIR/common.sh"

cd "$PROJECT_DIR" || exit 1

# A pull request analysis finds its new lines by diffing against the target branch, which
# must exist in the clone: Codemagic clones the source branch only. Without it, Sonar
# detects no changed file and reports no issue on the merge request.
if [ -n "${CI_MERGE_REQUEST_TARGET_BRANCH_NAME:-}" ]; then
    TARGET="$CI_MERGE_REQUEST_TARGET_BRANCH_NAME"
    forge_log "fetching the target branch $TARGET"
    git fetch --quiet origin "+refs/heads/$TARGET:refs/remotes/origin/$TARGET" \
        || forge_die "cannot fetch the target branch $TARGET: Sonar would report no issue"
fi

# MobSFScan, in SonarQube generic issue format. The project's .mobsf (at its root) wins over
# the forge default config. Relative report path: no space can split FORGE_SONAR_ARGS.
MOBSF_REPORT="build/reports/mobsfscan/mobsfscan.json"
# On CI, mobsfscan is installed in its own venv: system pip refuses --user installs on recent
# images (PEP 668). Locally, an installed mobsfscan is used, or the scan is skipped.
if [ "${FORGE_MOBSFSCAN:-true}" = "true" ]; then
    MOBSF=""
    MOBSF_VENV="${FORGE_MOBSFSCAN_VENV:-$HOME/.cache/forge-mobsfscan}"
    if command -v mobsfscan >/dev/null 2>&1; then
        MOBSF="mobsfscan"
    elif [ -x "$MOBSF_VENV/bin/mobsfscan" ]; then
        MOBSF="$MOBSF_VENV/bin/mobsfscan"
    elif [ -n "${CI:-}" ]; then
        forge_log "installing mobsfscan in $MOBSF_VENV"
        { python3 -m venv "$MOBSF_VENV" && "$MOBSF_VENV/bin/pip" install --quiet mobsfscan; } \
            || forge_die "cannot install mobsfscan (FORGE_MOBSFSCAN=false to skip it)"
        MOBSF="$MOBSF_VENV/bin/mobsfscan"
    fi
    if [ -n "$MOBSF" ]; then
        set -- --sonarqube --no-fail -o "$MOBSF_REPORT"
        [ -f .mobsf ] || set -- "$@" --config "$FORGE_DIR/config/mobsfscan.mobsf"
        mkdir -p "$(dirname "$MOBSF_REPORT")"
        forge_log "mobsfscan"
        "$MOBSF" "$@" . >/dev/null || forge_die "mobsfscan failed"
        FORGE_SONAR_ARGS="$FORGE_SONAR_ARGS -Dsonar.externalIssuesReportPaths=$MOBSF_REPORT"
    else
        forge_log "mobsfscan not installed: no security scan (local run)"
    fi
fi

# shellcheck disable=SC2086 # the task list is split on purpose
set -- ${FORGE_TEST_SONAR_TASKS:-test koverXmlReportSonarCoverage sonar}

forge_log "tests + sonar: $*"
# shellcheck disable=SC2086 # Sonar arguments and extra arguments are split on purpose
forge_gradle "$@" $FORGE_SONAR_ARGS --stacktrace --no-configuration-cache ${FORGE_GRADLE_ARGS:-}
