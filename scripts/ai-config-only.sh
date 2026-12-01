#!/usr/bin/env bash
# Does a pull request change nothing but ai-config-owned content? Run inside a
# full-history checkout of the consumer repo:
#
#   scripts/ai-config-only.sh <base-ref> <head-sha>
#
# Prints `only=true|false` and `reason=<text>`, always exits 0. Tested by
# test/ai-config-only.test.sh.
#
# The ownership list is not here: it is ai-config's classifier, which every
# consumer carries as .claude/hooks/ai-config-only-change.sh (ai-config
# shared/42, "Not a hook"). This is the glue of ai-config's
# actions/ai-config-only-change workflow_dispatch arm: the range runs from the
# merge base of origin/<base-ref> and the head, and the BASE commit's copy of
# the classifier judges it, captured first so a missing or empty copy is a
# refusal, never an empty script that exits 0. A head that edits the
# classifier is judged by the copy it replaces.
#
# Any doubt reads only=false: a git error, a head or base that does not
# resolve, a base with no or an empty copy, a copy that exits non-zero (the
# classifier's own refusals: an empty range, a merge head, a path it does not
# own, a lockfile line outside ai-config's closure).
set -uo pipefail

no() { echo "only=false"; printf 'reason=%s\n' "$(printf '%s' "$1" | tr -d '\r\n')"; exit 0; }

base_ref="${1:-}" head_sha="${2:-}"
# Also the refusal for a missing argument and a head or base that does not resolve.
b=$(git merge-base "refs/remotes/origin/$base_ref" "$head_sha" 2>/dev/null) || no "no merge base of origin/$base_ref and '$head_sha'"
s=$(git show "$b:.claude/hooks/ai-config-only-change.sh" 2>/dev/null)
[ -n "$s" ] || no "the base has no or an empty .claude/hooks/ai-config-only-change.sh"
# An empty range (the head is already in the base) is one of its refusals.
bash -c "$s" ai-config-only-change "$b" "$head_sha" >/dev/null 2>&1 || no "the base's classifier refuses $b..$head_sha"
echo "only=true"
echo "reason=the base's classifier accepts $b..$head_sha"
