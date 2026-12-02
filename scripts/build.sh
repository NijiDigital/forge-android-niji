#!/bin/sh
# Builds one variant of the application, for Codemagic or locally.
#
# Settings:
#   FORGE_VARIANT             Gradle variant name, required (e.g. prodRealRelease)
#   FORGE_BUILD_TYPE          apk (assemble) or aab (bundle), default: apk
#   FORGE_GRADLE_MODULE       Gradle module, default: :app
#   FORGE_VERSION_CODE_PREFIX Prefix added to the CI build number to compute -PversionCode
#                             (optional; the project must accept -PversionCode)
#   FORGE_GRADLE_ARGS         extra Gradle arguments (optional)
#
# Build number: PROJECT_BUILD_NUMBER (Codemagic), then CI_PIPELINE_IID (GitLab), then 1.
set -eu

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$SCRIPT_DIR/common.sh"

: "${FORGE_VARIANT:?FORGE_VARIANT is required (e.g. prodRealRelease)}"

case "${FORGE_BUILD_TYPE:-apk}" in
    apk) ACTION=assemble ;;
    aab) ACTION=bundle ;;
    *) forge_die "FORGE_BUILD_TYPE must be apk or aab (got: $FORGE_BUILD_TYPE)" ;;
esac

cd "$PROJECT_DIR" || exit 1

# local.properties is not versioned: the SDK location is all the build needs in it.
if [ -n "${ANDROID_SDK_ROOT:-}" ]; then
    printf 'sdk.dir=%s\n' "$ANDROID_SDK_ROOT" >local.properties
fi

VERSION_CODE_ARG=""
if [ -n "${FORGE_VERSION_CODE_PREFIX:-}" ]; then
    BUILD_NUMBER="${PROJECT_BUILD_NUMBER:-${CI_PIPELINE_IID:-1}}"
    VERSION_CODE_ARG="-PversionCode=$((BUILD_NUMBER + FORGE_VERSION_CODE_PREFIX))"
fi

# Gradle task names capitalise the variant: assemble + ProdRealRelease.
VARIANT_TASK="$(printf '%s' "$FORGE_VARIANT" | awk '{ printf "%s%s", toupper(substr($0, 1, 1)), substr($0, 2) }')"
TASK="${FORGE_GRADLE_MODULE:-:app}:$ACTION$VARIANT_TASK"
forge_log "build: $TASK ${VERSION_CODE_ARG}"

# shellcheck disable=SC2086 # optional arguments are split on purpose
forge_gradle "$TASK" $VERSION_CODE_ARG ${FORGE_GRADLE_ARGS:-}
