#!/usr/bin/env bash
# Tests for scripts/pin-bump-reproduces.sh, on a throwaway consumer repository
# and a throwaway "shared" repository standing in for boonty-io/.github.
# The expected bump heads are written here with sed, not with pin-bump.sh, so
# the test does not take the script's word for what a bump is.
# Run: test/pin-bump-reproduces.test.sh
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
sut="$here/../scripts/pin-bump-reproduces.sh"
work="$(mktemp -d)"; trap 'rm -rf "$work"' EXIT
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
fail=0; n=0
ok() { n=$((n+1)); echo "✓ $1"; }
ko() { n=$((n+1)); fail=$((fail+1)); echo "✗ $1"; }
g() { git -C "$1" -c user.name=t -c user.email=t@t "${@:2}"; }

# The shared repo: OLD -> NEW -> NEW2 on main, SIDE on a branch off NEW (not on main).
shared="$work/shared"; git init -q -b main "$shared"
OLD="$(g "$shared" commit -q --allow-empty -m old && git -C "$shared" rev-parse HEAD)"
NEW="$(g "$shared" commit -q --allow-empty -m new && git -C "$shared" rev-parse HEAD)"
g "$shared" checkout -q -b side; SIDE="$(g "$shared" commit -q --allow-empty -m side && git -C "$shared" rev-parse HEAD)"
g "$shared" checkout -q main
NEW2="$(g "$shared" commit -q --allow-empty -m new2 && git -C "$shared" rev-parse HEAD)"
# The script under test runs <shared-dir>/scripts/pin-bump.sh: this checkout's copy.
mkdir -p "$shared/scripts"; cp "$here/../scripts/pin-bump.sh" "$shared/scripts/"

# The consumer: base `staging` pins OLD, plus a file that is not a pin.
c="$work/consumer"; git init -q -b staging "$c"
mkdir -p "$c/.github/workflows" "$c/src"
cat > "$c/.github/workflows/ci.yml" <<EOF
on: pull_request
jobs:
  r:
    uses: boonty-io/.github/.github/workflows/ci-request.yml@$OLD # main
  b:
    runs-on: ubuntu-latest
    steps:
      - uses: boonty-io/.github/.github/actions/ci-status@$OLD # main
EOF
echo 'console.log(1)' > "$c/src/app.js"
g "$c" add -A; g "$c" commit -q -m base
BASE0="$(git -C "$c" rev-parse HEAD)"

branch() { # <name> <from> <sed program on ci.yml> [extra shell in the tree]: commit a head
  g "$c" checkout -q -B "$1" "$2"
  sed -E "$3" "$c/.github/workflows/ci.yml" > "$c/ci.tmp" && mv "$c/ci.tmp" "$c/.github/workflows/ci.yml"
  [ -z "${4:-}" ] || (cd "$c" && eval "$4")
  g "$c" add -A; g "$c" commit -q --allow-empty -m "$1"
  git -C "$c" rev-parse HEAD
  g "$c" checkout -q staging
}
run() { out="$("$sut" "$c" staging "$1" "$2" "$shared" 2>&1)"; rc=$?; echo "  ↳ rc=$rc $(tail -1 <<<"$out" | cut -c1-110)" >&2; }

# 1. the bump the workflow would make reproduces
H="$(branch good "$BASE0" "s/@$OLD/@$NEW/")"
run "$H" "$NEW"
if [ "$rc" = 0 ]; then ok "a pin-only bump to NEW reproduces"; else ko "good bump: rc=$rc $out"; fi

# 2. the same bump claimed for another sha on main does not
run "$H" "$NEW2"
if [ "$rc" != 0 ]; then ok "a bump claimed for another sha does not reproduce"; else ko "claimed sha ignored"; fi

# 3. a head bumped to a sha off main does not
H3="$(branch side "$BASE0" "s/@$OLD/@$SIDE/")"
run "$H3" "$SIDE"
if [ "$rc" != 0 ]; then ok "a bump to a sha off main does not reproduce"; else ko "off-main bump reproduced"; fi

# 4. a bump that also changes a non-pin file does not
H4="$(branch extra "$BASE0" "s/@$OLD/@$NEW/" "echo 'console.log(2)' > src/app.js")"
run "$H4" "$NEW"
if [ "$rc" != 0 ]; then ok "a bump plus another change does not reproduce"; else ko "extra change reproduced"; fi

# 5. a bump that also changes a workflow line beside the pins does not
H5="$(branch wf "$BASE0" "s/@$OLD/@$NEW/; s/runs-on: ubuntu-latest/runs-on: self-hosted/")"
run "$H5" "$NEW"
if [ "$rc" != 0 ]; then ok "a bump plus another workflow edit does not reproduce"; else ko "workflow edit reproduced"; fi

# 6. a partial bump (one pin left at OLD) does not
H6="$(branch partial "$BASE0" "0,/@$OLD/s//@$NEW/")"
run "$H6" "$NEW"
if [ "$rc" != 0 ]; then ok "a partial bump does not reproduce"; else ko "partial bump reproduced"; fi

# 7. a head with no change at all does not
H7="$(branch nochange "$BASE0" "s/x^//")"
run "$H7" "$NEW"
if [ "$rc" != 0 ]; then ok "an empty head does not reproduce"; else ko "empty head reproduced"; fi

# 7b. an empty head claimed for a sha pin-bump.sh refuses (off main) does not:
# pin-bump.sh leaves the tree unchanged, so only its refusal stops a match
run "$H7" "$SIDE"
if [ "$rc" != 0 ] && grep -q 'refused' <<<"$out"; then ok "an empty head claimed for a sha off main does not reproduce"; else ko "empty head, off-main claim: rc=$rc $out"; fi

# 8. the base moving on after the bump keeps it reproducible (merge base)
g "$c" checkout -q staging; echo 'console.log(3)' > "$c/src/app.js"; g "$c" commit -q -am later
run "$H" "$NEW"
if [ "$rc" = 0 ]; then ok "a base that moved after the bump still reproduces"; else ko "moved base: rc=$rc $out"; fi

# 9. a base that moved its own pins since the bump was made is refused
g "$c" checkout -q -B moved staging
sed -E "s/@$OLD/@$NEW/" "$c/.github/workflows/ci.yml" > "$c/ci.tmp" && mv "$c/ci.tmp" "$c/.github/workflows/ci.yml"
g "$c" commit -q -am "hand bump on the base"; g "$c" checkout -q staging
out="$("$sut" "$c" moved "$H" "$NEW" "$shared" 2>&1)"; rc=$?
if [ "$rc" != 0 ] && grep -q 'base moved its pins' <<<"$out"; then ok "a base that moved its pins is refused"; else ko "moved pins: rc=$rc $out"; fi

# 10. a malformed sha or a missing head ref fails, never passes
run "$H" main
if [ "$rc" != 0 ]; then ok "a non-sha target fails"; else ko "non-sha target passed"; fi
run 2222222222222222222222222222222222222222 "$NEW"
if [ "$rc" != 0 ]; then ok "an unknown head fails"; else ko "unknown head passed"; fi

# 11. the run leaves no worktree behind in the consumer clone
if [ "$(git -C "$c" worktree list | wc -l | tr -d ' ')" = 1 ]; then ok "no worktree left behind"; else ko "worktrees: $(git -C "$c" worktree list)"; fi

echo "$((n-fail))/$n passed"
[ "$fail" = 0 ]
