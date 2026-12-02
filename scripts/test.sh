#!/bin/sh
# Runs the project's unit tests.
#
# Settings:
#   FORGE_TEST_TASKS      Gradle tasks (default: test)
#   FORGE_GRADLE_ARGS     extra Gradle arguments (optional)
set -eu

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$SCRIPT_DIR/common.sh"

cd "$PROJECT_DIR" || exit 1

forge_log "tests: ${FORGE_TEST_TASKS:-test}"
# shellcheck disable=SC2086 # task list and extra arguments are split on purpose
forge_gradle ${FORGE_TEST_TASKS:-test} ${FORGE_GRADLE_ARGS:-}
