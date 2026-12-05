#!/usr/bin/env bash
# Static checks on rulesets/repos/*.json and their `gates/verified` checks.
#  - every required `gates/verified` is pinned to integration 15368 (GitHub
#    Actions, which posts it): unpinned, any status of that name satisfies it.
#  - release exemption: in a repository whose staging or develop ruleset
#    requires `gates/verified`, no ruleset naming refs/heads/main requires it,
#    so a delivery PR (staging→main, develop→main) is not blocked. A
#    ~DEFAULT_BRANCH include is not checked.
#  - api-pos staging requires it.
# Run: test/rulesets-files.test.sh
set -uo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.." || exit 1
fail=0
ok() { echo "✓ $1"; }
ko() { fail=$((fail+1)); echo "✗ $1"; }

# The required contexts of the rulesets including <ref>, one per line, as `context integration_id`.
checks() { # checks <file> <ref>
  jq -r --arg ref "$2" '.[] | select(.conditions.ref_name.include | index($ref))
    | .rules[] | select(.type == "required_status_checks")
    | .parameters.required_status_checks[] | "\(.context) \(.integration_id)"' "$1"
}

# The required contexts of the rulesets that reach main, in the same format.
# Unlike `checks`, an include reaches main when it is refs/heads/main, ~ALL,
# ~DEFAULT_BRANCH (every repository with a file here defaults to main), or an
# fnmatch pattern matching refs/heads/main — unless an exclude does too.
main_checks() { # main_checks <file>
  jq -r 'def glob2re: "^" + (gsub("\\."; "\\.") | gsub("\\*\\*"; "\u0000") | gsub("\\*"; "[^/]*")
      | gsub("\\?"; "[^/]") | gsub("\u0000"; ".*")) + "$";
    def main: . == "~ALL" or . == "~DEFAULT_BRANCH" or (. as $p | "refs/heads/main" | test($p | glob2re));
    .[] | select(any(.conditions.ref_name.include[]; main) and (any(.conditions.ref_name.exclude[]?; main) | not))
    | .rules[] | select(.type == "required_status_checks")
    | .parameters.required_status_checks[] | "\(.context) \(.integration_id)"' "$1"
}

files=(rulesets/repos/*.json)
[ "${#files[@]}" -gt 1 ] || { echo "✗ no rulesets/repos files"; exit 1; }

bad="$(jq -r '.[] | .name as $n | .rules[] | select(.type == "required_status_checks")
  | .parameters.required_status_checks[] | select(.context == "gates/verified" and .integration_id != 15368)
  | "\(input_filename) \($n)"' "${files[@]}")"
if [ -z "$bad" ]; then ok "every gates/verified is pinned to integration 15368"; else ko "gates/verified not pinned to 15368: $bad"; fi

for f in "${files[@]}"; do
  if checks "$f" refs/heads/staging | grep -q '^gates/verified ' || checks "$f" refs/heads/develop | grep -q '^gates/verified '; then
    if checks "$f" refs/heads/main | grep -q '^gates/verified '; then ko "$f: main requires gates/verified next to an integration branch: delivery PRs would block"
    else ok "$f: gates/verified on the integration branch, not on main"; fi
  fi
done

if checks rulesets/repos/api-pos.json refs/heads/staging | grep -qx 'gates/verified 15368'; then ok "api-pos staging requires gates/verified"
else ko "api-pos staging does not require gates/verified"; fi

# coauthor-check (docs/coauthor-check.md): required on the pilots' staging,
# pinned to GitHub Actions, and never on a ruleset reaching main (main_checks), whose
# delivery PRs carry history from before the rule (no history is rewritten).
for r in webapp-admin webapp-business api-webapp; do
  if checks "rulesets/repos/$r.json" refs/heads/staging | grep -qx 'coauthor / coauthor-check 15368'; then ok "$r staging requires coauthor / coauthor-check"
  else ko "$r staging does not require coauthor / coauthor-check pinned to 15368"; fi
done
for f in "${files[@]}"; do
  if main_checks "$f" | grep -q '^coauthor / coauthor-check '; then ko "$f: main requires coauthor-check: delivery PRs would block on old commits"; fi
done

# main_checks sees every way an include reaches main, and honours an exclude.
fx="$(mktemp)"; trap 'rm -f "$fx"' EXIT
for inc in refs/heads/main '~ALL' '~DEFAULT_BRANCH' 'refs/heads/*' 'refs/heads/ma?n' 'refs/**'; do
  for exc in '' refs/heads/main; do
    jq -n --arg i "$inc" --arg e "$exc" '[{conditions: {ref_name: {include: [$i], exclude: ([$e] - [""])}},
      rules: [{type: "required_status_checks", parameters: {required_status_checks: [{context: "x", integration_id: 1}]}}]}]' > "$fx"
    got="$(main_checks "$fx")"; want="x 1"; [ -n "$exc" ] && want=""
    if [ "$got" = "$want" ]; then ok "main_checks include=$inc exclude=${exc:-none}"
    else ko "main_checks include=$inc exclude=${exc:-none}: got '$got', want '$want'"; fi
  done
done
for inc in refs/heads/staging 'refs/heads/main-*' 'refs/heads/release/*'; do
  jq -n --arg i "$inc" '[{conditions: {ref_name: {include: [$i], exclude: []}},
    rules: [{type: "required_status_checks", parameters: {required_status_checks: [{context: "x", integration_id: 1}]}}]}]' > "$fx"
  if [ -z "$(main_checks "$fx")" ]; then ok "main_checks ignores include=$inc"; else ko "main_checks matched include=$inc"; fi
done

echo; [ "$fail" -eq 0 ] && echo "all passed" || echo "$fail failed"
[ "$fail" -eq 0 ]
