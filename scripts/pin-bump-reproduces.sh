#!/usr/bin/env bash
# pin-bump-reproduces.sh <consumer-dir> <base-ref> <head-sha> <new-sha> <shared-dir>
#
# Exit 0 only when the pull request head <head-sha> is exactly what
# scripts/pin-bump.sh makes of its merge base with <base-ref> for <new-sha>:
# the same tree, byte for byte. gates-verify's `bump` job runs it for a PR
# from chore/bump-boonty-github titled `chore(ci): bump boonty-io/.github to
# <new-sha>` (scripts/gates-verify.sh exempt_pin_bump).
#
# <consumer-dir> is a clone of the consumer with the history of <base-ref> and
# <head-sha>; <shared-dir> a clone of boonty-io/.github with main's history, the
# one whose scripts/pin-bump.sh runs. pin-bump.sh refuses unless every pin is
# one sha, <new-sha> is on main and the old pin is its ancestor. Also refused:
# a base tip whose pins differ from the merge base's (the base moved its pins
# since the bump was made, so the daily run rebuilds the branch instead).
# Nothing from the head runs: the merge base's files are read and rewritten
# in a scratch worktree, with hooks off and replace objects ignored, and
# removed on exit. Network-free. Tested by test/pin-bump-reproduces.test.sh.
set -uo pipefail
[ "$#" = 5 ] || { echo "usage: pin-bump-reproduces.sh <consumer-dir> <base-ref> <head-sha> <new-sha> <shared-dir>" >&2; exit 2; }
dir="$1"; base="$2"; head="$3"; new="$4"; shared="$5"
no() { echo "pin-bump-reproduces.sh: $*" >&2; exit 1; }
export GIT_NO_REPLACE_OBJECTS=1
g() { git -C "$dir" -c core.hooksPath=/dev/null "$@"; }

[[ "$new" =~ ^[0-9a-f]{40}$ ]] || no "target '$new' is not a 40-hex sha"
[[ "$head" =~ ^[0-9a-f]{40}$ ]] || no "head '$head' is not a 40-hex sha"
g cat-file -e "$head^{commit}" 2>/dev/null || no "head $head is not in $dir"
mb="$(g merge-base "$base" "$head" 2>/dev/null)" || no "no merge base of $base and $head"
tip="$(g rev-parse --verify -q "$base^{commit}")" || no "no commit at $base"

pins() { # the sorted set of pin refs in .github/ at <commit>
  g grep -hoE "^[[:space:]]*(-[[:space:]]+)?uses:[[:space:]]*['\"]?boonty-io/\\.github/[^@'\"[:space:]]+@[^'\"[:space:]#]+" "$1" -- .github \
    | sed -E 's/.*@//' | sort -u
}
[ "$(pins "$tip")" = "$(pins "$mb")" ] || no "the base moved its pins since the bump was made ($base)"

wt="$(mktemp -d)"; trap 'g worktree remove --force "$wt" >/dev/null 2>&1; rm -rf "$wt"' EXIT
g worktree add -q --detach "$wt" "$mb" 2>/dev/null || no "cannot check out the merge base $mb"
"$shared/scripts/pin-bump.sh" "$wt" "$new" "$shared" || no "pin-bump.sh refused the merge base (above)"
git -C "$wt" -c core.hooksPath=/dev/null add -A
got="$(git -C "$wt" write-tree)" || no "cannot write the reproduced tree"
want="$(g rev-parse "$head^{tree}")"
[ "$got" = "$want" ] || no "head tree $want is not the reproduced bump $got"
echo "pin-bump-reproduces.sh: $head is the bump of $mb to $new"
