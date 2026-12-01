#!/usr/bin/env bash
# Fixture tests for scripts/ai-config-only.sh: every doubt reads only=false.
# Run: test/ai-config-only.test.sh
#
# The classifier the fixture repos carry is a pinned copy of ai-config's
# hooks/ai-config-only-change.sh (test/fixtures/ai-config-classifier/, taken
# from boonty-io/ai-config cd43c5d5128dc8b7bcbfdfe81db3c357a5846351, the
# unrendered source: LOCK_PACKAGES and UNVERIFIED_PATHS are empty). It is a test
# input only; at run time the script reads each consumer's own base copy.
# AI_CONFIG_CLASSIFIER overrides the path, to try a newer copy.
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
script="$here/../scripts/ai-config-only.sh"
classifier="${AI_CONFIG_CLASSIFIER:-$here/fixtures/ai-config-classifier/ai-config-only-change.sh}"
work="$(mktemp -d)"; trap 'rm -rf "$work"' EXIT
export GIT_CEILING_DIRECTORIES="$work" GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
fail=0; n=0
[ -s "$classifier" ] || { echo "✗ no classifier at $classifier"; exit 1; }
# The fixture is ai-config blob 7e53f45f… of hooks/ai-config-only-change.sh at commit cd43c5d5…; refresh
# both lines together (docs/on-demand-ci.md, "Opt-in: ai-config-only pull requests").
fixture_blob=7e53f45fe762343cd5bf1c866b970c24417213e0
fixture_sha256=89716059678bbec324062978dbd60f6bb1e6b8c7f5b46e54baed72b1f3998de4
if [ -z "${AI_CONFIG_CLASSIFIER:-}" ]; then
  n=$((n + 1))
  got_sha=$( (sha256sum "$classifier" 2>/dev/null || shasum -a 256 "$classifier") | cut -d' ' -f1)
  got_blob=$(git hash-object "$classifier")
  if [ "$got_sha" = "$fixture_sha256" ] && [ "$got_blob" = "$fixture_blob" ]; then echo "✓ fixture is ai-config blob $fixture_blob (sha256 $fixture_sha256)"
  else echo "✗ fixture drifted: sha256 $got_sha, blob $got_blob"; fail=$((fail + 1)); fi
fi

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
commit() { git -C "$R" add -A && git -C "$R" commit -qm "$1"; }

# new_repo <name> [classifier content | none] : `main` (and origin/main) holds the
# classifier copy, package.json and pnpm-lock.yaml at ai-config 0.70.1, then a branch `pr`.
new_repo() {
  R="$work/$1"; mkdir -p "$R/.claude/hooks" "$R/.github/workflows"
  git -C "$R" init -q -b main
  echo base > "$R/AGENTS.md"; echo x > "$R/app.ts"; echo 'name: ci-request' > "$R/.github/workflows/ci-request.yml"
  case "${2-real}" in
    real) cp "$classifier" "$R/.claude/hooks/ai-config-only-change.sh" ;;
    none) ;;
    *) printf '%s' "$2" > "$R/.claude/hooks/ai-config-only-change.sh" ;;
  esac
  pkg 0.70.1 1.3.0; lock 0.70.1 1.3.0
  commit base
  git -C "$R" update-ref refs/remotes/origin/main HEAD
  git -C "$R" checkout -qb pr
}

expect() {
  local name="$1" want="$2" base="${3:-main}" head="${4:-$(git -C "$R" rev-parse HEAD)}"
  n=$((n + 1))
  local got; got="$(cd "$R" && "$script" "$base" "$head")"
  if printf '%s\n' "$got" | grep -qxF "only=$want"; then echo "✓ $name: only=$want"
  else echo "✗ $name: expected only=$want, got:"; printf '%s\n' "$got" | sed 's/^/    /'; fail=$((fail + 1)); fi
}

new_repo owned; echo bumped > "$R/AGENTS.md"; echo s > "$R/.claude/hooks/x.sh"; commit owned
expect "owned files only" true
new_repo mixed; echo bumped > "$R/AGENTS.md"; echo y > "$R/app.ts"; commit mixed
expect "owned + app.ts in one commit" false
new_repo twocommits; echo bumped > "$R/AGENTS.md"; commit owned; echo y > "$R/app.ts"; commit code
expect "an owned commit, then a non-owned one" false
new_repo ownedlast; echo y > "$R/app.ts"; commit code; echo bumped > "$R/AGENTS.md"; commit owned
expect "a non-owned commit under an owned top commit" false
new_repo nocopy none; echo bumped > "$R/AGENTS.md"; commit owned
expect "base has no classifier (unreadable list)" false
new_repo emptycopy ''; echo bumped > "$R/AGENTS.md"; commit owned
expect "base classifier is empty (empty list)" false
new_repo badhead; echo bumped > "$R/AGENTS.md"; commit owned
expect "head sha does not resolve" false main 0123456789abcdef0123456789abcdef01234567
# With no merge base, an empty base would let the classifier fall back to HEAD^..HEAD.
new_repo nobase; echo bumped > "$R/AGENTS.md"; commit owned
expect "base branch not fetched" false staging
new_repo samehead
expect "head is the merge base (empty range)" false
new_repo selfvouch; printf '#!/usr/bin/env bash\nexit 0\n' > "$R/.claude/hooks/ai-config-only-change.sh"; echo y > "$R/app.ts"; commit selfvouch
expect "head rewrites the classifier to exit 0: the base copy judges" false
new_repo callerwf; echo bumped > "$R/AGENTS.md"; echo 'name: ci-request # with: ai-config-only-workflows' > "$R/.github/workflows/ci-request.yml"; commit caller
expect "a PR that edits its own ci-request.yml (where the opt-in inputs live)" false
new_repo basemoved; echo bumped > "$R/AGENTS.md"; commit owned; pr=$(git -C "$R" rev-parse HEAD)
git -C "$R" checkout -q main; echo z > "$R/app.ts"; commit base-moves; git -C "$R" update-ref refs/remotes/origin/main HEAD
expect "origin/main moved on after the PR branched: only the PR's own range is judged" true main "$pr"

# lockfile: decided by the ownership list
new_repo bump; pkg 0.70.2 1.3.0; lock 0.70.2 1.3.0; echo bumped > "$R/AGENTS.md"; commit bump
expect "package.json + pnpm-lock.yaml moving only @boonty-io/ai-config" true
new_repo lockonly; lock 0.70.2 1.3.0; commit lock
expect "pnpm-lock.yaml without package.json" false
new_repo lockother; pkg 0.70.2 1.3.0; lock 0.70.2 1.3.1; commit bump
expect "a bump whose lockfile also moves left-pad (outside ai-config's closure)" false

echo; echo "$((n - fail))/$n passed"
[ "$fail" -eq 0 ]
