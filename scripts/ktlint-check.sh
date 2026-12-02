#!/bin/sh
# ktlint ratchet: a Kotlin file may keep the violations it already has, but may not gain new
# ones. The comparison is made against a base revision, file by file.
#
# Usage:
#   forge/scripts/ktlint-check.sh --staged        # pre-commit: index vs HEAD
#   forge/scripts/ktlint-check.sh --base <rev>    # CI: working tree vs <rev>
#
# On GitLab CI, pass the merge base of the merge request: --base "$CI_MERGE_REQUEST_DIFF_BASE_SHA"
# (it is in the source branch history, unlike origin/<target branch>, which is not fetched).
# Any other ref is reduced to its merge base with HEAD when the history allows it.
#
# Exit codes: 0 nothing new, 1 new violations, 2 usage, 3 ktlint could not run.
#
# Repository paths are assumed to contain no space.

set -u

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$SCRIPT_DIR/common.sh"

ROOT_DIR="$(git rev-parse --show-toplevel)"
cd "$ROOT_DIR" || exit 2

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

if [ "$MODE" = base ]; then
    if ! git rev-parse --verify --quiet "$BASE_REF^{commit}" >/dev/null; then
        echo "ktlint-check: unknown base revision: $BASE_REF" >&2
        exit 2
    fi
    if MERGE_BASE="$(git merge-base HEAD "$BASE_REF" 2>/dev/null)"; then
        BASE_REF="$MERGE_BASE"
    fi
    FILES="$(git diff --name-only --diff-filter=ACMR "$BASE_REF" HEAD -- '*.kt' '*.kts')"
else
    FILES="$(git diff --cached --name-only --diff-filter=ACMR -- '*.kt' '*.kts')"
fi
[ -n "$FILES" ] || exit 0

TMP="$(forge_tmpdir)" || {
    echo "ktlint-check: cannot create a temporary directory." >&2
    exit 3
}
trap 'rm -rf "$TMP"' EXIT

CURRENT="$TMP/current"
BASE_TREE="$TMP/base"
mkdir -p "$CURRENT" "$BASE_TREE"
if [ -f .editorconfig ]; then
    cp .editorconfig "$CURRENT/.editorconfig"
    cp .editorconfig "$BASE_TREE/.editorconfig"
fi

if [ "$MODE" = staged ]; then
    BASE_REV=HEAD
    # shellcheck disable=SC2086 # repository paths contain no space
    git checkout-index --prefix="$CURRENT/" -- $FILES
else
    BASE_REV="$BASE_REF"
    for path in $FILES; do
        [ -f "$path" ] || continue
        mkdir -p "$CURRENT/$(dirname "$path")"
        cp "$path" "$CURRENT/$path"
    done
fi
for path in $FILES; do
    if git cat-file -e "$BASE_REV:$path" 2>/dev/null; then
        mkdir -p "$BASE_TREE/$(dirname "$path")"
        git show "$BASE_REV:$path" >"$BASE_TREE/$path"
    fi
done

CURRENT_LOG="$TMP/current.log"
if forge_lint_gradle "$CURRENT" "$TMP/build" "$CURRENT_LOG" ktlintCheck; then
    exit 0
fi

CURRENT_VIOLATIONS="$(forge_findings "$CURRENT" "$CURRENT_LOG")"
if [ -z "$CURRENT_VIOLATIONS" ]; then
    echo "ktlint-check: ktlint could not run." >&2
    tail -n 20 "$CURRENT_LOG" >&2
    exit 3
fi

BASE_LOG="$TMP/base.log"
BASE_VIOLATIONS=""
if ! forge_lint_gradle "$BASE_TREE" "$TMP/build" "$BASE_LOG" ktlintCheck; then
    BASE_VIOLATIONS="$(forge_findings "$BASE_TREE" "$BASE_LOG")"
fi

# Number of violations of a file ($2) in a list ($1), matching the path literally.
count() {
    printf '%s\n' "$1" | awk -v prefix="$2:" 'index($0, prefix) == 1 { n++ } END { print n + 0 }'
}

REGRESSED=""
for path in $(printf '%s\n' "$CURRENT_VIOLATIONS" | cut -d: -f1 | sort -u); do
    before="$(count "$BASE_VIOLATIONS" "$path")"
    after="$(count "$CURRENT_VIOLATIONS" "$path")"
    [ "$after" -gt "$before" ] || continue
    REGRESSED="${REGRESSED}${REGRESSED:+ }$path"
    echo "$path: $after ktlint violation(s), $before in the base revision" >&2
    printf '%s\n' "$CURRENT_VIOLATIONS" | awk -v prefix="$path:" 'index($0, prefix) == 1' >&2
done

[ -n "$REGRESSED" ] || exit 0

echo "" >&2
echo "New ktlint violations. Format them, then re-stage:" >&2
echo "  forge/scripts/ktlint-format.sh $REGRESSED" >&2
exit 1
