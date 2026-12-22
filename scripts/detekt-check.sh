#!/bin/sh
# detekt on Kotlin files, in the standalone lint build: no project configuration, no secrets
# needed. The project policy is tightened to zero finding (lint-build/detekt-overrides.yml).
#
# Usage:
#   forge/scripts/detekt-check.sh --staged        # pre-commit: staged files, zero finding
#   forge/scripts/detekt-check.sh --base <rev>    # ratchet, working tree vs <rev>
#
# --staged fails on any finding in the staged files.
# --base is a ratchet, like ktlint-check.sh: a file touched since <rev> may keep the findings
# it already had there (under its old path if renamed), but may not gain new ones. It reproduces locally the ratchet of the
# GitLab template (.forge_detekt), which runs the detekt CLI on its own, without the forge
# or Gradle. <rev> is reduced to its merge base with HEAD when the
# history allows it.
#
# Exit codes: 0 nothing new, 1 findings (new ones with --base), 2 usage,
# 3 detekt could not run.
#
# Repository paths are assumed to contain no space.

set -u

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$SCRIPT_DIR/common.sh"

usage() {
    echo "usage: $0 --staged | --base <rev>" >&2
    exit 2
}

MODE=""
BASE_REF=""
case "${1:-}" in
    --staged)
        MODE=staged
        ;;
    --base)
        MODE=base
        BASE_REF="${2:-}"
        [ -n "$BASE_REF" ] || usage
        ;;
    *)
        usage
        ;;
esac

ROOT_DIR="$(git rev-parse --show-toplevel)"
cd "$ROOT_DIR" || exit 2

if [ "$MODE" = base ]; then
    if ! git rev-parse --verify --quiet "$BASE_REF^{commit}" >/dev/null; then
        echo "detekt-check: unknown base revision: $BASE_REF" >&2
        exit 2
    fi
    if MERGE_BASE="$(git merge-base HEAD "$BASE_REF" 2>/dev/null)"; then
        BASE_REF="$MERGE_BASE"
    fi
    CHANGES="$(forge_kotlin_changes "$BASE_REF" HEAD)"
else
    CHANGES="$(forge_kotlin_changes --cached)"
fi
FILES="$(forge_changed_paths "$CHANGES")"
[ -n "$FILES" ] || exit 0

TMP="$(forge_tmpdir)" || {
    echo "detekt-check: cannot create a temporary directory." >&2
    exit 3
}
trap 'rm -rf "$TMP"' EXIT

CURRENT="$TMP/current"
mkdir -p "$CURRENT"
if [ "$MODE" = staged ]; then
    # shellcheck disable=SC2086 # repository paths contain no space
    git checkout-index --prefix="$CURRENT/" -- $FILES
else
    for path in $FILES; do
        [ -f "$path" ] || continue
        mkdir -p "$CURRENT/$(dirname "$path")"
        cp "$path" "$CURRENT/$path"
    done
fi

CURRENT_LOG="$TMP/current.log"
forge_log "detekt on the $MODE Kotlin files"
if forge_lint_gradle "$CURRENT" "$TMP/build" "$CURRENT_LOG" detekt; then
    exit 0
fi

CURRENT_FINDINGS="$(forge_findings "$CURRENT" "$CURRENT_LOG")"
if [ -z "$CURRENT_FINDINGS" ]; then
    echo "detekt-check: detekt could not run." >&2
    tail -n 20 "$CURRENT_LOG" >&2
    exit 3
fi

if [ "$MODE" = staged ]; then
    printf '%s\n' "$CURRENT_FINDINGS" >&2
    echo "" >&2
    echo "detekt findings in staged Kotlin files." >&2
    exit 1
fi

# Ratchet: the same files, as they were in the base revision.
BASE_TREE="$TMP/base"
mkdir -p "$BASE_TREE"
for path in $FILES; do
    old_path="$(forge_base_path "$CHANGES" "$path")"
    if git cat-file -e "$BASE_REF:$old_path" 2>/dev/null; then
        mkdir -p "$BASE_TREE/$(dirname "$path")"
        git show "$BASE_REF:$old_path" >"$BASE_TREE/$path"
    fi
done

BASE_LOG="$TMP/base.log"
BASE_FINDINGS=""
if [ -n "$(ls -A "$BASE_TREE")" ] \
    && ! forge_lint_gradle "$BASE_TREE" "$TMP/build" "$BASE_LOG" detekt; then
    BASE_FINDINGS="$(forge_findings "$BASE_TREE" "$BASE_LOG")"
fi

# Number of findings of a file ($2) in a list ($1), matching the path literally.
count() {
    printf '%s\n' "$1" | awk -v prefix="$2:" 'index($0, prefix) == 1 { n++ } END { print n + 0 }'
}

REGRESSED=""
for path in $(printf '%s\n' "$CURRENT_FINDINGS" | cut -d: -f1 | sort -u); do
    before="$(count "$BASE_FINDINGS" "$path")"
    after="$(count "$CURRENT_FINDINGS" "$path")"
    [ "$after" -gt "$before" ] || continue
    REGRESSED="${REGRESSED}${REGRESSED:+ }$path"
    echo "$path: $after detekt finding(s), $before in the base revision" >&2
    printf '%s\n' "$CURRENT_FINDINGS" | awk -v prefix="$path:" 'index($0, prefix) == 1' >&2
done

[ -n "$REGRESSED" ] || exit 0

echo "" >&2
echo "New detekt findings in: $REGRESSED" >&2
exit 1
