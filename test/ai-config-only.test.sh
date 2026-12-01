#!/usr/bin/env bash
# Fixture tests for scripts/ai-config-only.sh: every doubt reads only=false.
# Run: test/ai-config-only.test.sh
#
# The stub classifier below stands in for ai-config's
# `.claude/hooks/ai-config-only-change.sh`, to test the glue (which copy runs,
# on which range, what a failure reads as). The ownership list itself lives only
# in ai-config: set AI_CONFIG_CLASSIFIER to a copy of ai-config's
# hooks/ai-config-only-change.sh to also run the real-list cases (lockfile
# included); without it they print `skip`.
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
script="$here/../scripts/ai-config-only.sh"
work="$(mktemp -d)"; trap 'rm -rf "$work"' EXIT
export GIT_CEILING_DIRECTORIES="$work" GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
fail=0; n=0

STUB='#!/usr/bin/env bash
paths=$(git diff --name-only "$1" "$2") || exit 1
[ -n "$paths" ] || exit 1
while IFS= read -r p; do case $p in AGENTS.md | .claude/*) ;; *) exit 1 ;; esac; done <<<"$paths"'

# new_repo <dir> <classifier content|""> : a repo whose `main` (and origin/main)
# holds the classifier copy at .claude/hooks, then a branch `pr` off it.
new_repo() {
  local d="$work/$1"; mkdir -p "$d/.claude/hooks"
  git -C "$d" init -q -b main
  echo base > "$d/AGENTS.md"; echo 'x' > "$d/app.ts"
  [ "$2" = none ] || printf '%s\n' "$2" > "$d/.claude/hooks/ai-config-only-change.sh"
  git -C "$d" add -A && git -C "$d" commit -qm base
  git -C "$d" update-ref refs/remotes/origin/main HEAD
  git -C "$d" checkout -qb pr
  R="$d"
}
commit() { git -C "$R" add -A && git -C "$R" commit -qm "$1"; }

expect() {
  local name="$1" want="$2" base="${3:-main}" head="${4:-$(git -C "$R" rev-parse HEAD)}"
  n=$((n + 1))
  local got; got="$(cd "$R" && "$script" "$base" "$head")"
  if printf '%s\n' "$got" | grep -qxF "only=$want"; then echo "✓ $name: only=$want"
  else echo "✗ $name: expected only=$want, got:"; printf '%s\n' "$got" | sed 's/^/    /'; fail=$((fail + 1)); fi
}

# --- the glue, with the stub classifier
new_repo owned "$STUB"; echo bumped > "$R/AGENTS.md"; echo s > "$R/.claude/hooks/x.sh"; commit owned
expect "owned files only" true
new_repo mixed "$STUB"; echo bumped > "$R/AGENTS.md"; echo y > "$R/app.ts"; commit mixed
expect "owned + app.ts (mixed)" false
new_repo nocopy none; echo bumped > "$R/AGENTS.md"; commit owned
expect "base has no classifier (unreadable list)" false
new_repo emptycopy ""; echo bumped > "$R/AGENTS.md"; commit owned
expect "base classifier is empty (empty list)" false
new_repo badhead "$STUB"; echo bumped > "$R/AGENTS.md"; commit owned
expect "head sha does not resolve" false main 0123456789abcdef0123456789abcdef01234567
new_repo nobase "$STUB"; echo bumped > "$R/AGENTS.md"; commit owned
expect "base branch not fetched" false staging
new_repo samehead "$STUB"
expect "head is the merge base (empty range)" false
new_repo selfvouch "$STUB"; printf '#!/usr/bin/env bash\nexit 0\n' > "$R/.claude/hooks/ai-config-only-change.sh"; echo y > "$R/app.ts"; commit selfvouch
expect "head rewrites the classifier to exit 0: the base copy judges" false
new_repo refuses 'exit 1'; echo bumped > "$R/AGENTS.md"; commit owned
expect "classifier exits 1" false

# --- the real ownership list (ai-config's classifier), lockfile included
LOCK='lockfileVersion: '"'"'9.0'"'"'

settings:
  autoInstallPeers: true
  excludeLinksFromLockfile: false

importers:

  .:
    devDependencies:
      '"'"'@boonty-io/ai-config'"'"':
        specifier: AIV
        version: AIV
      left-pad:
        specifier: LPV
        version: LPV

packages:

  '"'"'@boonty-io/ai-config@AIV'"'"':
    resolution: {integrity: sha512-AAAA}

  left-pad@LPV:
    resolution: {integrity: sha512-BBBB}

snapshots:

  '"'"'@boonty-io/ai-config@AIV'"'"': {}

  left-pad@LPV: {}'
lock() { printf '%s\n' "$LOCK" | sed "s/AIV/$1/g; s/LPV/$2/g" > "$R/pnpm-lock.yaml"; }
pkg() { printf '{\n  "devDependencies": {\n    "@boonty-io/ai-config": "%s",\n    "left-pad": "%s"\n  }\n}\n' "$1" "$2" > "$R/package.json"; }
real_repo() { new_repo "$1" "$(cat "$AI_CONFIG_CLASSIFIER")"; pkg 0.70.1 1.3.0; lock 0.70.1 1.3.0; commit deps; git -C "$R" update-ref refs/remotes/origin/main HEAD; }

if [ -r "${AI_CONFIG_CLASSIFIER:-}" ]; then
  real_repo r-owned; echo bumped > "$R/AGENTS.md"; commit owned
  expect "real list: AGENTS.md only" true
  # With no merge base, an empty base would let the real classifier fall back to HEAD^..HEAD.
  expect "real list: AGENTS.md only, base branch not fetched" false staging
  real_repo r-mixed; echo bumped > "$R/AGENTS.md"; echo y > "$R/app.ts"; commit mixed
  expect "real list: AGENTS.md + app.ts" false
  real_repo r-bump; pkg 0.70.2 1.3.0; lock 0.70.2 1.3.0; echo bumped > "$R/AGENTS.md"; commit bump
  expect "real list: package.json + pnpm-lock.yaml moving only @boonty-io/ai-config" true
  real_repo r-lockonly; lock 0.70.2 1.3.0; commit lock
  expect "real list: pnpm-lock.yaml without package.json" false
  real_repo r-lockother; pkg 0.70.2 1.3.0; lock 0.70.2 1.3.1; commit bump
  expect "real list: the lockfile also moves left-pad" false
else
  echo "skip: real-list cases (set AI_CONFIG_CLASSIFIER to ai-config's hooks/ai-config-only-change.sh)"
fi

echo; echo "$((n - fail))/$n passed"
[ "$fail" -eq 0 ]
