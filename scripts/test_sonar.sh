#!/bin/sh
# Runs the unit tests, the coverage and the SonarQube analysis in a single Gradle
# invocation.
#
# Kover produces the coverage from the test run, so the tests are not executed twice and no
# artifact has to be passed between jobs — the forge keeps none.
#
# Settings:
#   FORGE_TEST_SONAR_TASKS  Gradle tasks (default: "test koverXmlReportSonarCoverage sonar")
#   FORGE_GRADLE_ARGS       extra Gradle arguments (optional)
set -eu

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$SCRIPT_DIR/common.sh"

cd "$PROJECT_DIR" || exit 1

# shellcheck disable=SC2086 # the task list is split on purpose
set -- ${FORGE_TEST_SONAR_TASKS:-test koverXmlReportSonarCoverage sonar}

forge_log "tests + sonar: $*"
# shellcheck disable=SC2086 # Sonar arguments and extra arguments are split on purpose
forge_gradle "$@" $FORGE_SONAR_ARGS --stacktrace --no-configuration-cache ${FORGE_GRADLE_ARGS:-}
