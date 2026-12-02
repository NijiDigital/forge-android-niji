#!/bin/sh
# Runs detekt with the project policy (detekt/detekt-config.yml by default).
#
# Settings:
#   FORGE_DETEKT_CONFIG   detekt policy, relative to the project root
#                         (default: detekt/detekt-config.yml)
#   FORGE_GRADLE_ARGS     extra Gradle arguments (optional)
set -eu

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$SCRIPT_DIR/common.sh"

cd "$PROJECT_DIR" || exit 1

forge_log "detekt"
# shellcheck disable=SC2086 # FORGE_GRADLE_ARGS is a list of arguments
forge_gradle detekt ${FORGE_GRADLE_ARGS:-}
