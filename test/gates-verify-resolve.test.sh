#!/usr/bin/env bash
# Tests for the jq filters of the "Resolve an ai-config or pin bump PR" step in
# .github/workflows/gates-verify.yml, read out of the workflow itself, so the
# branch rules there cannot drift from scripts/gates-verify.sh's exempt_bump
# and exempt_pin_bump, and the two filters never both resolve one PR.
# Run: test/gates-verify-resolve.test.sh
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
wf="$here/../.github/workflows/gates-verify.yml"
work="$(mktemp -d)"; trap 'rm -rf "$work"' EXIT
fail=0

# The program is the single-quoted argument of `version="$(jq -r '...' pr.json`.
python3 - "$wf" > "$work/filter.jq" <<'PY'
import re, sys
s = open(sys.argv[1]).read()
m = re.search(r"version=\"\$\(jq -r '(.*?)' pr\.json", s, re.S)
if not m:
    sys.exit("resolve filter not found in " + sys.argv[1])
print(m.group(1))
PY
[ -s "$work/filter.jq" ] || { echo "✗ could not read the resolve filter from the workflow"; exit 1; }

title='chore(deps): bump @boonty-io/ai-config to v0.110.0'
expect() { # <want version or empty> <label> <headRefName> [isCrossRepository] [title]
  printf '{"state":"OPEN","isCrossRepository":%s,"title":"%s","headRefName":"%s"}\n' "${4:-false}" "${5:-$title}" "$3" > "$work/pr.json"
  got="$(jq -r -f "$work/filter.jq" "$work/pr.json" 2>/dev/null || true)"
  if [ "$got" = "$1" ]; then echo "✓ $2"; else echo "✗ $2: want '$1', got '$got'"; fail=$((fail + 1)); fi
}

expect 0.110.0 "the per-version branch of the title's version resolves" chore/bump-ai-config-v0.110.0
expect 0.110.0 "the stable branch resolves, the version from the title" chore/bump-ai-config-latest
expect "" "a per-version branch of another version does not" chore/bump-ai-config-v0.109.0
expect "" "a branch that only starts with the stable name does not" chore/bump-ai-config-latest-b
expect "" "a fork on the stable branch does not" chore/bump-ai-config-latest true
expect "" "the stable branch without a bump title does not" chore/bump-ai-config-latest false "feat: x"

# Both rules name the same stable branch.
if grep -qF '"chore/bump-ai-config-latest"' "$here/../scripts/gates-verify.sh"; then
  echo "✓ gates-verify.sh names the stable branch"
else
  echo "✗ gates-verify.sh does not name the stable branch"; fail=$((fail + 1))
fi

# --- the pin-bump resolve filter (`pin_sha="$(jq -r '...' pr.json`) ---
python3 - "$wf" > "$work/pin.jq" <<'PY2'
import re, sys
s = open(sys.argv[1]).read()
m = re.search(r"pin_sha=\"\$\(jq -r '(.*?)' pr\.json", s, re.S)
if not m:
    sys.exit("pin resolve filter not found in " + sys.argv[1])
print(m.group(1))
PY2
[ -s "$work/pin.jq" ] || { echo "✗ could not read the pin resolve filter from the workflow"; exit 1; }
sha=ccbd01cfd9c1dcac3260f99093b8d4e7dc3fc43c
ptitle="chore(ci): bump boonty-io/.github to $sha"
expectp() { # <want sha or empty> <label> <headRefName> [isCrossRepository] [title] [state]
  printf '{"state":"%s","isCrossRepository":%s,"title":"%s","headRefName":"%s"}\n' "${6:-OPEN}" "${4:-false}" "${5:-$ptitle}" "$3" > "$work/pr.json"
  got="$(jq -r -f "$work/pin.jq" "$work/pr.json" 2>/dev/null || true)"
  if [ "$got" = "$1" ]; then echo "✓ pin: $2"; else echo "✗ pin: $2: want '$1', got '$got'"; fail=$((fail + 1)); fi
}
expectp "$sha" "the stable branch with a full sha resolves" chore/bump-boonty-github
expectp "" "a branch that only starts with the stable name does not" chore/bump-boonty-github-x
expectp "" "another branch does not" chore/bump-ai-config-latest
expectp "" "a fork does not" chore/bump-boonty-github true
expectp "" "a closed PR does not" chore/bump-boonty-github false "$ptitle" CLOSED
expectp "" "a short sha does not" chore/bump-boonty-github false "chore(ci): bump boonty-io/.github to ${sha:0:12}"
expectp "" "an uppercase sha does not" chore/bump-boonty-github false "chore(ci): bump boonty-io/.github to $(tr a-f A-F <<<"$sha")"
expectp "" "a title with a prefix does not" chore/bump-boonty-github false "x $ptitle"
expectp "" "a title with a suffix does not" chore/bump-boonty-github false "$ptitle x"

# The two filters never both resolve one PR: each title, on each branch.
both=0
for t in "$title" "$ptitle"; do
  for b in chore/bump-ai-config-latest chore/bump-ai-config-v0.110.0 chore/bump-boonty-github; do
    printf '{"state":"OPEN","isCrossRepository":false,"title":"%s","headRefName":"%s"}\n' "$t" "$b" > "$work/pr.json"
    v="$(jq -r -f "$work/filter.jq" "$work/pr.json" 2>/dev/null || true)"
    p="$(jq -r -f "$work/pin.jq" "$work/pr.json" 2>/dev/null || true)"
    if [ -n "$v" ] && [ -n "$p" ]; then echo "✗ both filters resolve '$t' on $b"; both=$((both + 1)); fi
  done
done
if [ "$both" = 0 ]; then echo "✓ the ai-config and pin filters are exclusive"; else fail=$((fail + both)); fi

# Both rules name the same pin branch and title shape.
if grep -qF '.head_ref == "chore/bump-boonty-github"' "$here/../scripts/gates-verify.sh" \
   && grep -qF 'bump boonty-io/\\.github to (?<s>[0-9a-f]{40})\\z' "$here/../scripts/gates-verify.sh"; then
  echo "✓ gates-verify.sh names the pin branch and title shape"
else
  echo "✗ gates-verify.sh does not name the pin branch and title shape"; fail=$((fail + 1))
fi

[ "$fail" -eq 0 ] && echo "all passed" || echo "$fail failed"
exit "$fail"
