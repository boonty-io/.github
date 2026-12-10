#!/usr/bin/env bash
# Tests for scripts/pin-bump.sh and scripts/pin-bump-plan.sh, on a throwaway
# consumer tree and a throwaway "shared" repository standing in for
# boonty-io/.github. Run: test/pin-bump.test.sh
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
sut="$here/../scripts/pin-bump.sh"
plan="$here/../scripts/pin-bump-plan.sh"
work="$(mktemp -d)"; trap 'rm -rf "$work"' EXIT
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
fail=0; n=0
ok() { n=$((n+1)); echo "✓ $1"; }
ko() { n=$((n+1)); fail=$((fail+1)); echo "✗ $1"; }

# The shared repo: OLD -> NEW on main, SIDE on a branch off OLD (not on main).
shared="$work/shared"
git init -q -b main "$shared"
c() { git -C "$shared" -c user.name=t -c user.email=t@t commit -q --allow-empty -m "$1"; git -C "$shared" rev-parse HEAD; }
OLD="$(c old)"; NEW="$(c new)"
git -C "$shared" checkout -q -b side "$OLD"; SIDE="$(c side)"; git -C "$shared" checkout -q main

consumer() { # <dir> <sha-for-workflows> <sha-for-actions>: a consumer tree
  local d="$1"
  mkdir -p "$d/.github/workflows" "$d/.github/actions/x"
  cat > "$d/.github/workflows/ci.yml" <<EOF
name: ci
on: pull_request
jobs:
  request:
    uses: boonty-io/.github/.github/workflows/ci-request.yml@$2 # main
  build:
    runs-on: ubuntu-latest
    steps:
      # boonty-io/.github/.github/actions/ci-status@$2 is mentioned in a comment
      - uses: actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1 # v7.0.1
      - uses: boonty-io/.github/.github/actions/ci-status@$2 # main
        with:
          note: "uses: boonty-io/.github is quoted here"
EOF
  cat > "$d/.github/workflows/other.yaml" <<EOF
name: other
on: push
jobs:
  g:
    uses: 'boonty-io/.github/.github/workflows/gates-verify.yml@$2' # main
EOF
  cat > "$d/.github/actions/x/action.yml" <<EOF
runs:
  using: composite
  steps:
    - uses: boonty-io/.github/.github/actions/install-release-tool@$3 # main
EOF
}

run() { out="$("$sut" "$@" 2>&1)"; rc=$?; }

# 1. a bump rewrites the pin on every pin line, and nothing else
d="$work/c1"; consumer "$d" "$OLD" "$OLD"; cp -R "$d" "$work/c1.before"
run "$d" "$NEW" "$shared"
if [ "$rc" = 0 ]; then ok "bump exits 0"; else ko "bump exits $rc: $out"; fi
if [ "$(grep -rc "$NEW" "$d/.github" | awk -F: '{s+=$2} END {print s}')" = 4 ]; then ok "4 pin lines now at NEW"
else ko "pin lines at NEW: $(grep -rn "$NEW" "$d/.github")"; fi
if grep -q "actions/ci-status@$OLD is mentioned in a comment" "$d/.github/workflows/ci.yml"; then ok "a comment naming the pin is left alone"
else ko "the comment line was rewritten"; fi
if [ "$(diff -r "$work/c1.before" "$d" | grep -c '^[<>]')" = 8 ]; then ok "only the 4 pin lines changed"
else ko "diff: $(diff -r "$work/c1.before" "$d")"; fi
if grep -qxF "    uses: 'boonty-io/.github/.github/workflows/gates-verify.yml@$NEW' # main" "$d/.github/workflows/other.yaml"; then
  ok "quoting and the # main comment are kept"; else ko "other.yaml: $(cat "$d/.github/workflows/other.yaml")"; fi
if grep -qF "install-release-tool@$NEW # main" "$d/.github/actions/x/action.yml"; then ok "actions/ is covered"
else ko "action.yml not bumped"; fi

# 2. already at NEW: exit 3, nothing touched
run "$d" "$NEW" "$shared"
if [ "$rc" = 3 ]; then ok "already current exits 3"; else ko "already current exits $rc: $out"; fi

# 3. mixed shas are refused, nothing touched
d="$work/c3"; consumer "$d" "$OLD" "$NEW"; cp -R "$d" "$work/c3.before"
run "$d" "$NEW" "$shared"
if [ "$rc" = 1 ] && grep -q 'more than one' <<<"$out"; then ok "mixed shas refused"; else ko "mixed shas: rc=$rc $out"; fi
if diff -rq "$work/c3.before" "$d" >/dev/null; then ok "refusal leaves the tree as it was"; else ko "refusal changed the tree"; fi

# 4. a ref that is not a 40-hex sha is refused
d="$work/c4"; consumer "$d" main main
run "$d" "$NEW" "$shared"
if [ "$rc" = 1 ] && grep -q 'not a commit sha' <<<"$out"; then ok "a branch ref is refused"; else ko "branch ref: rc=$rc $out"; fi

# 5. a downgrade is refused
d="$work/c5"; consumer "$d" "$NEW" "$NEW"
run "$d" "$OLD" "$shared"
if [ "$rc" = 1 ] && grep -q 'not an ancestor' <<<"$out"; then ok "a downgrade is refused"; else ko "downgrade: rc=$rc $out"; fi

# 6. a target off main is refused, even when it descends from the old pin
d="$work/c6"; consumer "$d" "$OLD" "$OLD"
run "$d" "$SIDE" "$shared"
if [ "$rc" = 1 ] && grep -q 'not on main' <<<"$out"; then ok "a target off main is refused"; else ko "off main: rc=$rc $out"; fi

# 7. an old pin unknown to the shared repo is refused
d="$work/c7"; consumer "$d" 1111111111111111111111111111111111111111 1111111111111111111111111111111111111111
run "$d" "$NEW" "$shared"
if [ "$rc" = 1 ] && grep -q 'not an ancestor' <<<"$out"; then ok "an unknown old pin is refused"; else ko "unknown old: rc=$rc $out"; fi

# 8. no pins at all is refused
d="$work/c8"; mkdir -p "$d/.github/workflows"; printf 'name: x\n' > "$d/.github/workflows/x.yml"
run "$d" "$NEW" "$shared"
if [ "$rc" = 1 ] && grep -q 'no boonty-io/.github pin' <<<"$out"; then ok "no pins refused"; else ko "no pins: rc=$rc $out"; fi

# 9. a target that is not 40-hex is a usage error
run "$work/c1" main "$shared"
if [ "$rc" = 2 ]; then ok "a non-sha target is a usage error"; else ko "non-sha target: rc=$rc $out"; fi

# --- pin-bump-plan.sh: what to do with the stable branch ---
p() { printf '%s' "$1" | "$plan" 2>&1; }
expect() { # <facts> <action>
  local got; got="$(p "$1" | jq -r .action 2>/dev/null)"
  if [ "$got" = "$2" ]; then ok "plan $1 -> $2"; else ko "plan $1 -> '$got', want $2 ($(p "$1"))"; fi
}
expect '{"branch_exists":false,"foreign_commits":0,"open_pr":null,"same_tree":false}' create
expect '{"branch_exists":true,"foreign_commits":0,"open_pr":7,"same_tree":false}' update
expect '{"branch_exists":true,"foreign_commits":0,"open_pr":null,"same_tree":true}' update
expect '{"branch_exists":true,"foreign_commits":0,"open_pr":7,"same_tree":true}' unchanged
expect '{"branch_exists":true,"foreign_commits":2,"open_pr":7,"same_tree":false}' leave
# The consumer is already current (pin-bump.sh exit 3): an open App-owned bump
# PR the base has overtaken is closed; one with foreign commits is left; with
# no open PR there is nothing to do.
expect '{"branch_exists":true,"foreign_commits":0,"open_pr":7,"same_tree":false,"current":true}' close
expect '{"branch_exists":true,"foreign_commits":1,"open_pr":7,"same_tree":false,"current":true}' leave
expect '{"branch_exists":true,"foreign_commits":0,"open_pr":null,"same_tree":false,"current":true}' current
expect '{"branch_exists":false,"foreign_commits":0,"open_pr":null,"same_tree":false,"current":true}' current
expect '{"branch_exists":true,"foreign_commits":0,"open_pr":7,"same_tree":false,"current":false}' update
if printf '{"branch_exists":true,"foreign_commits":0,"open_pr":7,"same_tree":false,"current":"yes"}' | "$plan" >/dev/null 2>&1; then ko "plan accepts a non-boolean current"; else ok "plan refuses a non-boolean current"; fi
if printf '{"branch_exists":"yes"}' | "$plan" >/dev/null 2>&1; then ko "plan accepts bad facts"; else ok "plan refuses bad facts"; fi

# foreign: the App's own commits, and its commits rebased by GitHub, are not
# foreign; a human's commit, a human's amend of the App's commit, and a commit
# under a look-alike address are.
B='1+app[bot]@users.noreply.github.com'
f() { "$plan" foreign "$B" <<<"$1"; }
if [ "$(f "$B $B")" = 0 ]; then ok "the App's commit is not foreign"; else ko "App commit counted: $(f "$B $B")"; fi
if [ "$(f "$B noreply@github.com")" = 0 ]; then ok "a GitHub UI rebase of the App's commit is not foreign"; else ko "UI rebase counted"; fi
if [ "$(f "x@y $B")" = 1 ]; then ok "a human-authored commit is foreign"; else ko "human author: $(f "x@y $B")"; fi
if [ "$(f "$B x@y")" = 1 ]; then ok "a human's amend of the App's commit is foreign"; else ko "human amend: $(f "$B x@y")"; fi
if [ "$(f "$(printf '%s %s\n%s %s\n%s %s' "$B" "$B" "2+app[bot]@users.noreply.github.com" "$B" "x@y" "x@y")")" = 2 ]; then
  ok "counts each foreign commit"; else ko "multi-line count wrong"; fi
if [ "$(f "")" = 0 ]; then ok "no commits, none foreign"; else ko "empty input: $(f "")"; fi

echo "$((n-fail))/$n passed"
[ "$fail" = 0 ]
