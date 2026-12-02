#!/bin/sh
# Formats Kotlin files with ktlint, in place, using the project configuration (.editorconfig).
# No IDE dependency.
#
# Usage: forge/scripts/ktlint-format.sh <files...>
#
# The files are copied into a mirror tree, formatted there, then copied back: the ktlint
# Gradle plugin only accepts source directories, not individual files. Fixable violations are
# always applied; the script exits 1 when some remain (they need a manual fix).
set -e

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$SCRIPT_DIR/common.sh"

# Physical root from the script location, so that the prefix comparison below uses the same
# Unicode normalisation as `cd ... && pwd` (macOS stores paths decomposed, git not).
ROOT_DIR="$(cd "$(dirname "$0")/../.." && pwd)"
[ "$#" -gt 0 ] || exit 0

TMP="$(forge_tmpdir)" || forge_die "cannot create a temporary directory"
trap 'rm -rf "$TMP"' EXIT
TREE="$TMP/tree"
mkdir -p "$TREE"
[ -f "$ROOT_DIR/.editorconfig" ] && cp "$ROOT_DIR/.editorconfig" "$TREE/.editorconfig"

RELATIVE_FILES=""
for file in "$@"; do
    absolute="$(cd "$(dirname "$file")" && pwd)/$(basename "$file")"
    case "$absolute" in
        "$ROOT_DIR"/*) relative="${absolute#"$ROOT_DIR"/}" ;;
        *)
            forge_die "not inside the repository: $file"
            ;;
    esac
    mkdir -p "$TREE/$(dirname "$relative")"
    cp "$absolute" "$TREE/$relative"
    RELATIVE_FILES="${RELATIVE_FILES}${RELATIVE_FILES:+,}$relative"
done

FORMAT_STATUS=0
forge_lint_gradle "$TREE" "$TMP/build" "$TMP/format.log" ktlintFormat || FORMAT_STATUS=$?

for relative in $(printf '%s' "$RELATIVE_FILES" | tr ',' '\n'); do
    cp "$TREE/$relative" "$ROOT_DIR/$relative"
done

if [ "$FORMAT_STATUS" -ne 0 ]; then
    echo "ktlint-format: violations left to fix by hand:" >&2
    REMAINING="$(forge_findings "$TREE" "$TMP/format.log")"
    if [ -n "$REMAINING" ]; then
        printf '%s\n' "$REMAINING" >&2
    else
        tail -n 20 "$TMP/format.log" >&2
    fi
    exit 1
fi

echo "ktlint-format: $# file(s) formatted." >&2
