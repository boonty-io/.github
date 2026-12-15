#!/usr/bin/env bash
# Static checks on rulesets/repos/*.json and their `gates/verified` checks.
#  - every required `gates/verified` is pinned to integration 15368 (GitHub
#    Actions, which posts it): unpinned, any status of that name satisfies it.
#  - release exemption: in a repository whose staging or develop ruleset
#    requires `gates/verified`, no ruleset naming refs/heads/main requires it,
#    so a delivery PR (staging→main, develop→main) is not blocked. A
#    ~DEFAULT_BRANCH include is not checked.
#  - the staging rulesets of api-pos, api-webapp, api-core, webapp-admin,
#    webapp-business and webapp-core require it, and github-delivery's
#    default-branch ruleset does.
#  - `base-guard / base-guard` is required on main, pinned to 15368, in exactly
#    the repos `base_guard_main` lists (docs/base-guard.md).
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

for r in api-pos api-webapp api-core webapp-admin webapp-business webapp-core; do
  if checks "rulesets/repos/$r.json" refs/heads/staging | grep -qx 'gates/verified 15368'; then ok "$r staging requires gates/verified"
  else ko "$r staging does not require gates/verified pinned to 15368"; fi
done

# github-delivery has no staging: its default branch is its integration branch,
# reached by a ~DEFAULT_BRANCH include (main_checks).
if main_checks rulesets/repos/github-delivery.json | grep -qx 'gates/verified 15368'; then ok "github-delivery main requires gates/verified"
else ko "github-delivery main does not require gates/verified pinned to 15368"; fi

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

# Spike sandbox (ai-config shared/59): boonty-io/spikes keeps main from deletion and
# force pushes and nothing else, so its spike branches stay free. Every other managed
# repository refuses to create a refs/heads/spike/** branch, with no bypass actor; a repo
# `spike start` accepts also refuses refs/heads/<repo>/**, the name a spike branch has.
SPIKE_TARGETS=" api-core api-pos api-webapp crm pos-android-e2e_autotests pos-app-android webapp-admin webapp-business webapp-core "

sandbox_ok() { # sandbox_ok <file>: main refuses deletion and force push; no PR rule, no check
  jq -e '([.[] | select(.conditions.ref_name.include | index("refs/heads/main")) | .rules[].type]
      | (index("deletion") != null) and (index("non_fast_forward") != null))
    and ([.[].rules[].type | select(. == "pull_request" or . == "required_status_checks")] | length == 0)' "$1" >/dev/null
}

spike_guard_ok() { # spike_guard_ok <file> <repo>: one active, bypass-free creation rule on the spike names
  local want='["refs/heads/spike/**"]'
  case "$SPIKE_TARGETS" in *" $2 "*) want="[\"refs/heads/spike/**\", \"refs/heads/$2/**\"]" ;; esac
  jq -e --argjson want "$want" '[.[] | select(.enforcement == "active" and .target == "branch"
      and (.conditions.ref_name.include | sort) == ($want | sort)
      and ((.bypass_actors // []) | length) == 0
      and any(.rules[]; .type == "creation"))] | length == 1' "$1" >/dev/null
}

s=rulesets/repos/spikes.json
if [ -f "$s" ] && sandbox_ok "$s"; then ok "spikes: main refuses deletion and force push, nothing else"
else ko "spikes: missing, or main not guarded, or a pull_request / required check rule"; fi
for f in "${files[@]}"; do
  r="$(basename "$f" .json)"
  [ "$r" = spikes ] && continue
  if spike_guard_ok "$f" "$r"; then ok "$r refuses spike branch names, no bypass"
  else ko "$r: no active, bypass-free creation rule on exactly its spike branch names"; fi
done

# No claude/* branches: every managed repository but the spike sandbox, .github's own
# file included, refuses to create a refs/heads/claude/** branch, with no bypass actor.
# Cloud sessions push their harness branch claude/<slug>; shared/41 wants <type>/<topic>.
claude_guard_ok() { # claude_guard_ok <file>: one active, bypass-free creation rule on claude/**
  jq -e '[.[] | select(.enforcement == "active" and .target == "branch"
      and .conditions.ref_name.include == ["refs/heads/claude/**"]
      and ((.conditions.ref_name.exclude // []) | length) == 0
      and ((.bypass_actors // []) | length) == 0
      and any(.rules[]; .type == "creation"))] | length == 1' "$1" >/dev/null
}
for r in github-delivery boonty-spend; do
  if [ -f "rulesets/repos/$r.json" ]; then ok "$r has a rulesets file"; else ko "$r has no rulesets file"; fi
done
# files[] holds no dotfile (no dotglob), so .github.json is named once, here.
for f in "${files[@]}" rulesets/repos/.github.json; do
  r="$(basename "$f" .json)"
  [ "$r" = spikes ] && continue
  if claude_guard_ok "$f"; then ok "$r refuses claude/** branches, no bypass"
  else ko "$r: no active, bypass-free creation rule on exactly refs/heads/claude/**"; fi
done

# Controls: each check refuses a broken fixture.
sx="$(mktemp)"
control() { # control <label> <check...>: the check must fail on $sx
  local label="$1"; shift
  if "$@"; then ko "control $label passed"; else ok "control: $label refused"; fi
}
cguard='{"name":"no-claude-branches","target":"branch","enforcement":"active","conditions":{"ref_name":{"include":["refs/heads/claude/**"],"exclude":[]}},"bypass_actors":[],"rules":[{"type":"creation"}]}'
jq -n --argjson g "$cguard" '[$g]' > "$sx"
if claude_guard_ok "$sx"; then ok "control: a correct claude guard passes"; else ko "control: a correct claude guard is refused"; fi
jq -n --argjson g "$cguard" '[$g | .bypass_actors = [{actor_id: 5, actor_type: "RepositoryRole", bypass_mode: "always"}]]' > "$sx"
control "claude bypass actor" claude_guard_ok "$sx"
jq -n --argjson g "$cguard" '[$g | .enforcement = "evaluate"]' > "$sx"
control "claude evaluate mode" claude_guard_ok "$sx"
jq -n --argjson g "$cguard" '[$g | .rules = [{type: "deletion"}]]' > "$sx"
control "claude no creation rule" claude_guard_ok "$sx"
jq -n --argjson g "$cguard" '[$g | .conditions.ref_name.exclude = ["refs/heads/claude/keep"]]' > "$sx"
control "claude exclude" claude_guard_ok "$sx"
jq -n --argjson g "$cguard" '[$g | .conditions.ref_name.include = ["refs/heads/claude/*"]]' > "$sx"
control "claude single-star" claude_guard_ok "$sx"
guard='{"name":"no-spike-branches","target":"branch","enforcement":"active","conditions":{"ref_name":{"exclude":[],"include":["refs/heads/spike/**","refs/heads/api-core/**"]}},"bypass_actors":[],"rules":[{"type":"creation"}]}'
jq -n --argjson g "$guard" '[$g]' > "$sx"
if spike_guard_ok "$sx" api-core; then ok "control: a correct guard passes"; else ko "control: a correct guard is refused"; fi
control "a target missing its repo pattern" spike_guard_ok "$sx" api-pos
jq -n '[]' > "$sx"; control "no guard" spike_guard_ok "$sx" docs
jq -n --argjson g "$guard" '[$g | .bypass_actors = [{actor_id: 5, actor_type: "RepositoryRole", bypass_mode: "always"}]]' > "$sx"
control "a bypass actor" spike_guard_ok "$sx" api-core
jq -n --argjson g "$guard" '[$g | .enforcement = "evaluate"]' > "$sx"; control "evaluate mode" spike_guard_ok "$sx" api-core
jq -n --argjson g "$guard" '[$g | .rules = [{type: "deletion"}]]' > "$sx"; control "no creation rule" spike_guard_ok "$sx" api-core
jq -n '[{conditions: {ref_name: {include: ["refs/heads/main"]}}, rules: [{type: "deletion"}, {type: "non_fast_forward"}, {type: "pull_request"}]}]' > "$sx"
control "a pull_request rule in the sandbox" sandbox_ok "$sx"
jq -n '[{conditions: {ref_name: {include: ["refs/heads/main"]}}, rules: [{type: "deletion"}]}]' > "$sx"
control "a sandbox main without non_fast_forward" sandbox_ok "$sx"
rm -f "$sx"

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

# ai-config main requires a code owner's review (ai-config#1921): its
# .github/CODEOWNERS owns the paths every Claude session runs as code, and an
# owner's approval binds only through an active ruleset on main with
# require_code_owner_review. Docs paths have no owner, so they need none.
code_owner_on_main_ok() { # code_owner_on_main_ok <file>
  jq -e '[.[] | select(.enforcement == "active")
    | select(.conditions.ref_name.include | index("refs/heads/main"))
    | .rules[] | select(.type == "pull_request")
    | select(.parameters.require_code_owner_review == true)] | length > 0' "$1" >/dev/null
}
if code_owner_on_main_ok rulesets/repos/ai-config.json; then ok "ai-config main requires code-owner review"
else ko "ai-config main does not require code-owner review"; fi
cx="$(mktemp)"
co='{"name":"Main","enforcement":"active","conditions":{"ref_name":{"include":["refs/heads/main"],"exclude":[]}},"rules":[{"type":"pull_request","parameters":{"require_code_owner_review":true}}]}'
jq -n --argjson r "$co" '[$r]' > "$cx"
if code_owner_on_main_ok "$cx"; then ok "control: a correct code-owner rule passes"; else ko "control: a correct code-owner rule is refused"; fi
for f in '.parameters.require_code_owner_review = false' '.enforcement = "evaluate"' '.conditions.ref_name.include = ["refs/heads/staging"]' '.type = "required_status_checks"'; do
  case "$f" in .type* | .param*) jq -n --argjson r "$co" "[\$r | .rules[0]$f]" > "$cx" ;; *) jq -n --argjson r "$co" "[\$r | $f]" > "$cx" ;; esac
  if code_owner_on_main_ok "$cx"; then ko "control: code-owner check passed with $f"; else ok "control: code-owner check refused $f"; fi
done
rm -f "$cx"

# base-guard (docs/base-guard.md): required on main only where the caller is on
# main and pins a .github commit that includes the Dependabot lane (#83).
# Without the caller, every PR into main waits forever on a missing check;
# with an older pin, Dependabot security PRs into main fail. A repo joins this
# list only after checking both on its main (boonty-io/.github#99).
base_guard_main=(api-core api-webapp webapp-admin webapp-business webapp-core)
base_guard_ok() { # base_guard_ok <file>: main requires base-guard / base-guard pinned to GitHub Actions
  main_checks "$1" | grep -qx 'base-guard / base-guard 15368'
}
for r in "${base_guard_main[@]}"; do
  if base_guard_ok "rulesets/repos/$r.json"; then ok "$r main requires base-guard / base-guard"
  else ko "$r main does not require base-guard / base-guard pinned to 15368"; fi
done
for f in "${files[@]}"; do
  r="$(basename "$f" .json)"
  case " ${base_guard_main[*]} " in *" $r "*) continue ;; esac
  if main_checks "$f" | grep -q '^base-guard / base-guard '; then ko "$f: main requires base-guard, but $r is not in base_guard_main (caller and #83 pin on main unchecked)"; fi
done
bad="$(jq -r '.[] | .name as $n | .rules[] | select(.type == "required_status_checks")
  | .parameters.required_status_checks[] | select(.context == "base-guard / base-guard" and .integration_id != 15368)
  | "\(input_filename) \($n)"' "${files[@]}")"
if [ -z "$bad" ]; then ok "every base-guard / base-guard is pinned to integration 15368"; else ko "base-guard not pinned to 15368: $bad"; fi
bx="$(mktemp)"; trap 'rm -f "$fx" "$bx"' EXIT
bg='{"name":"Main","enforcement":"active","conditions":{"ref_name":{"include":["refs/heads/main"],"exclude":[]}},"rules":[{"type":"required_status_checks","parameters":{"required_status_checks":[{"context":"base-guard / base-guard","integration_id":15368}]}}]}'
jq -n --argjson r "$bg" '[$r]' > "$bx"
if base_guard_ok "$bx"; then ok "control: a main ruleset requiring base-guard passes"; else ko "control: a correct base-guard rule is refused"; fi
for f in '.rules[0].parameters.required_status_checks[0].integration_id = 1' '.conditions.ref_name.include = ["refs/heads/staging"]' '.rules[0].parameters.required_status_checks[0].context = "base-guard"'; do
  jq -n --argjson r "$bg" "[\$r | $f]" > "$bx"
  if base_guard_ok "$bx"; then ko "control: base-guard check passed with $f"; else ok "control: base-guard check refused $f"; fi
done
rm -f "$bx"

echo; [ "$fail" -eq 0 ] && echo "all passed" || echo "$fail failed"
[ "$fail" -eq 0 ]
