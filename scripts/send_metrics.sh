#!/bin/sh
# Runs the SonarQube analysis, decorating the merge request when the pipeline is one.
#
# Settings:
#   FORGE_SONAR_TASKS     Gradle tasks (default: sonar). Use e.g.
#                         "koverXmlReportSonarCoverage detekt sonar" when the coverage and
#                         the detekt reports are not produced by the `sonar` task itself.
#   FORGE_GRADLE_ARGS     extra Gradle arguments (optional)
set -eu

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$SCRIPT_DIR/common.sh"

cd "$PROJECT_DIR" || exit 1

# shellcheck disable=SC2086 # the task list is split on purpose
set -- ${FORGE_SONAR_TASKS:-sonar}

forge_log "sonar: $*"
# shellcheck disable=SC2086 # Sonar arguments and extra arguments are split on purpose
forge_gradle "$@" $FORGE_SONAR_ARGS --stacktrace --no-configuration-cache ${FORGE_GRADLE_ARGS:-}
