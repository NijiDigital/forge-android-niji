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
# the forge default config. The report path given to Sonar is absolute: a -D property applies
# to every Gradle subproject, and Sonar resolves a relative path against each module's own
# directory (network/build/... instead of build/...), then fails on the missing file.
MOBSF_REPORT="$PROJECT_DIR/build/reports/mobsfscan/mobsfscan.json"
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
        # FORGE_SONAR_ARGS is split on spaces: the absolute path must not contain any.
        case "$MOBSF_REPORT" in
            *[[:space:]]*) forge_die "project path with spaces, cannot pass the MobSFScan report to Sonar (FORGE_MOBSFSCAN=false to skip it)" ;;
        esac
        # Without --type, the first source file found picks the rules: a single Swift file in the
        # project is enough to scan it with the iOS rules and skip the Kotlin and Java files.
        set -- --type android --sonarqube --no-fail -o "$MOBSF_REPORT"
        if [ -f .mobsf ]; then
            set -- "$@" --config "$PROJECT_DIR/.mobsf"
        else
            set -- "$@" --config "$FORGE_DIR/config/mobsfscan.mobsf"
        fi
        mkdir -p "$(dirname "$MOBSF_REPORT")"
        # A merge request scans its changed files only: a full scan takes minutes, and
        # mobsfscan groups the findings of a rule in one issue, so a new finding could hide
        # behind an old one in an unchanged file, which Sonar does not show on the request.
        MOBSF_SCOPE="whole project"
        if [ -n "${CI_MERGE_REQUEST_TARGET_BRANCH_NAME:-}" ]; then
            MOBSF_CHANGED="$PROJECT_DIR/build/reports/mobsfscan/changed-files.txt"
            git -c core.quotePath=false diff --name-only --diff-filter=ACMR \
                "refs/remotes/origin/$CI_MERGE_REQUEST_TARGET_BRANCH_NAME...HEAD" \
                -- '*.kt' '*.java' '*.xml' > "$MOBSF_CHANGED" \
                || forge_die "cannot list the files changed by the merge request"
            MOBSF_COUNT=0
            while IFS= read -r file; do
                set -- "$@" "$PROJECT_DIR/$file"
                MOBSF_COUNT=$((MOBSF_COUNT + 1))
            done < "$MOBSF_CHANGED"
            MOBSF_SCOPE="$MOBSF_COUNT changed files"
            # No file to scan: skip the scan, Sonar gets no report.
            [ "$MOBSF_COUNT" -gt 0 ] || MOBSF=""
        else
            set -- "$@" "$PROJECT_DIR"
        fi
        forge_log "mobsfscan: $MOBSF_SCOPE"
    fi
    if [ -n "$MOBSF" ]; then
        # mobsfscan runs its Kotlin/Java rules through the semgrep command, and skips them
        # silently when it is not in the PATH: the venv is not activated, so add its bin.
        MOBSF_PATH="$MOBSF_VENV/bin:$PATH"
        if ! PATH="$MOBSF_PATH" command -v semgrep >/dev/null 2>&1; then
            [ -z "${CI:-}" ] || forge_die "semgrep not found: mobsfscan would skip the Kotlin and Java files"
            forge_log "semgrep not found: mobsfscan skips the Kotlin and Java files (local run)"
        fi
        # Absolute file paths in the report: Sonar matches them whatever the module, where a
        # project-relative path would miss in submodules. mobsfscan shortens the paths under
        # the current directory, so it runs from the report directory.
        MOBSF_START="$(date +%s)"
        (cd "$(dirname "$MOBSF_REPORT")" && PATH="$MOBSF_PATH" "$MOBSF" "$@" >/dev/null) \
            || forge_die "mobsfscan failed"
        forge_log "mobsfscan done in $(($(date +%s) - MOBSF_START))s"
        # mobsfscan counts columns from 1 and Sonar from 0: a finding that ends its line, or an
        # empty range (manifests), makes the whole analysis fail. Keep the lines only.
        python3 - "$MOBSF_REPORT" <<'EOF' || forge_die "cannot adapt the mobsfscan report to Sonar"
import json, sys
path = sys.argv[1]
with open(path) as f:
    report = json.load(f)
for issue in report.get("issues", []):
    for location in [issue.get("primaryLocation", {}), *issue.get("secondaryLocations", [])]:
        text_range = location.get("textRange", {})
        text_range.pop("startColumn", None)
        text_range.pop("endColumn", None)
with open(path, "w") as f:
    json.dump(report, f)
EOF
        # Summary of the report in the log: Sonar only reports the issues it imports or
        # ignores at info level, so this is the only trace of what it was given.
        python3 - "$MOBSF_REPORT" <<'EOF' || forge_log "cannot summarise the mobsfscan report"
import json, sys
report = json.load(open(sys.argv[1]))
issues = report.get("issues", [])
located = [i for i in issues if i.get("primaryLocation", {}).get("filePath") not in (None, "", ".")]
fmt = "rules + impacts" if "rules" in report else "engineId/type/severity"
print(f"[forge] mobsfscan {report.get('mobsfscan_version', '?')}: {len(issues)} findings, "
      f"{len(located)} with a file, report format: {fmt}", file=sys.stderr)
for issue in located[:3]:
    print(f"[forge]   {issue.get('ruleId')} {issue['primaryLocation']['filePath']}", file=sys.stderr)
EOF
        FORGE_SONAR_ARGS="$FORGE_SONAR_ARGS -Dsonar.externalIssuesReportPaths=$MOBSF_REPORT"
    elif [ -z "${MOBSF_SCOPE:-}" ]; then
        forge_log "mobsfscan not installed: no security scan (local run)"
    fi
fi

# shellcheck disable=SC2086 # the task list is split on purpose
set -- ${FORGE_TEST_SONAR_TASKS:-test koverXmlReportSonarCoverage sonar}

forge_log "tests + sonar: $*"
# shellcheck disable=SC2086 # Sonar arguments and extra arguments are split on purpose
forge_gradle "$@" $FORGE_SONAR_ARGS --stacktrace --no-configuration-cache ${FORGE_GRADLE_ARGS:-}
