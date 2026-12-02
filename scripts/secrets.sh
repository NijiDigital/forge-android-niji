#!/bin/sh
# Prepares a GitLab CI job: SOPS binary, decrypted secrets, local.properties.
#
# Sourced by the forge GitLab template (before_script), so that the exported variables are
# visible to the job commands:
#
#   before_script:
#     - . forge/scripts/secrets.sh
#
# It is sourced, not executed: $0 is the caller's, so the forge is located from the project
# directory, and the caller's shell options are left untouched (no `set -e` here).
#
# Settings:
#   SOPS_AGE_KEY            age private key, masked CI/CD variable (required). Protected
#                           only if the MR branches are covered by the protected branch
#                           rules, otherwise the job never sees it.
#   FORGE_SECRETS_FILE      SOPS-encrypted dotenv file (default: secrets/mr.env.enc)
#   FORGE_SECRETS_ENABLED   false to skip the whole step (default: true)
#   FORGE_SOPS_VERSION      SOPS version downloaded when sops is not on PATH (default: 3.13.3)
#   FORGE_SOPS_SHA256       SHA-256 of that linux.amd64 binary; required when
#                           FORGE_SOPS_VERSION is overridden (see the release checksums file)
#
# Nothing is written outside the project.

SCRIPT_DIR="${CI_PROJECT_DIR:-$(pwd)}/forge/scripts"
. "$SCRIPT_DIR/common.sh"

forge_secrets() {
    if [ "${FORGE_SECRETS_ENABLED:-true}" != "true" ]; then
        forge_log "secrets bootstrap skipped (FORGE_SECRETS_ENABLED=${FORGE_SECRETS_ENABLED})"
        return 0
    fi

    _version="${FORGE_SOPS_VERSION:-3.13.3}"
    _sha256="${FORGE_SOPS_SHA256:-}"
    if [ -z "$_sha256" ] && [ "$_version" = "3.13.3" ]; then
        _sha256=e5bec3346a873ae91d871550f3e698c1aad962aff462a080e40f25fde17fef6b
    fi
    _secrets_file="$PROJECT_DIR/${FORGE_SECRETS_FILE:-secrets/mr.env.enc}"

    # A `sops` already on PATH (local run, preinstalled image) wins over the downloaded binary.
    _sops="$(command -v sops || true)"
    if [ -z "$_sops" ]; then
        _sops="$PROJECT_DIR/.tools/sops-$_version"
        if [ ! -x "$_sops" ]; then
            [ -n "$_sha256" ] || {
                forge_log "FORGE_SOPS_SHA256 is required with FORGE_SOPS_VERSION=$_version"
                return 1
            }
            mkdir -p "$PROJECT_DIR/.tools" || return 1
            curl -fsSL --retry 3 -o "$_sops.download" \
                "https://github.com/getsops/sops/releases/download/v${_version}/sops-v${_version}.linux.amd64" \
                || return 1
            if ! printf '%s  %s\n' "$_sha256" "$_sops.download" | sha256sum -c - >/dev/null; then
                rm -f "$_sops.download"
                forge_log "SOPS binary checksum mismatch (v$_version)"
                return 1
            fi
            chmod +x "$_sops.download" && mv "$_sops.download" "$_sops" || return 1
        fi
    fi

    if [ -z "${SOPS_AGE_KEY:-}" ]; then
        forge_log "SOPS_AGE_KEY is required: age private key, masked CI/CD variable."
        return 1
    fi
    if [ ! -f "$_secrets_file" ]; then
        forge_log "$_secrets_file is missing: encrypt the project secrets with SOPS (see forge/README.md)."
        return 1
    fi

    _decrypted="$(mktemp)" && [ -n "$_decrypted" ] || return 1
    if ! "$_sops" --decrypt --input-type dotenv --output-type dotenv "$_secrets_file" >"$_decrypted"; then
        rm -f "$_decrypted"
        forge_log "could not decrypt $_secrets_file"
        return 1
    fi
    # SOPS writes "key=value" verbatim (only newlines are escaped), so the file is parsed
    # instead of sourced: a value may contain quotes, $, &, spaces... Sourcing it would
    # either fail on an unmatched quote or execute part of the value.
    while IFS= read -r _line || [ -n "$_line" ]; do
        case "$_line" in
            '' | '#'*) continue ;;
        esac
        _key="${_line%%=*}"
        _value="${_line#*=}"
        case "$_key" in
            '' | *[!A-Za-z0-9_]*) continue ;;
        esac
        export "$_key=$_value"
    done <"$_decrypted"
    rm -f "$_decrypted"

    # local.properties is not versioned: the SDK location is all the CI needs in it.
    if [ -n "${ANDROID_SDK_ROOT:-}" ]; then
        printf 'sdk.dir=%s\n' "$ANDROID_SDK_ROOT" >"$PROJECT_DIR/local.properties"
    fi
}

forge_secrets
