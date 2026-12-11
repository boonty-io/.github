#!/usr/bin/env bash
# Static checks on .github/workflows/rulesets.yml.
#  - every rulesets/repos/*.json and rulesets/environments/*.json reaches its
#    script, dotfiles included: `.github.json` sat unapplied because a bare
#    `*.json` glob skips names starting with a dot.
#  - per event, the job's environment, mode, App credentials, token
#    permission and RULESETS_SKIP_BYPASS: only an apply may use the
#    `rulesets` environment (the write key); every plan uses `rulesets-plan`.
#  - PR plans run on workflow_run (after `ci`), never on pull_request_target,
#    which GitHub blocks by default in public repositories: only same-repo
#    pull_request runs that concluded success or failure are planned, a
#    workflow_run that lists no PR gets a concurrency group of its own, no checkout takes
#    a ref or another repository, and only the secret-less `report` job may
#    write the `rulesets/plan` commit status.
# Run: test/rulesets-workflow-files.test.sh
set -uo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.." || exit 1
wf=.github/workflows/rulesets.yml
fail=0
ok() { echo "✓ $1"; }
ko() { fail=$((fail+1)); echo "✗ $1"; }

files_check() { # files_check <script regex> <dir>
  local line args got="" want pat
  line="$(grep -E "$1" "$wf")" || { ko "no $1 call in $wf"; return; }
  # the file arguments: everything after "$OWNER" up to the redirection
  args="${line#*\"\$OWNER\"}"; args="${args%%>*}"
  for pat in $args; do
    case "$pat" in "$2"/*) ;; *) ko "unexpected argument $pat"; return ;; esac
    got+="$(compgen -G "$pat")"$'\n'
  done
  got="$(printf '%s' "$got" | sed '/^$/d' | sort -u)"
  want="$(find "$2" -maxdepth 1 -type f -name '*.json' | sort)"
  if [ -n "$want" ] && [ "$got" = "$want" ]; then ok "workflow passes every $2 file ($(wc -l <<<"$want" | tr -d ' '))"
  else ko "workflow file list differs from $2"; diff <(echo "$want") <(echo "$got") | sed 's/^/    /'; fi
}
files_check 'scripts/rulesets\.sh "\$MODE" "\$OWNER"' rulesets/repos
files_check 'scripts/environments\.sh plan "\$OWNER"' rulesets/environments

# wexpr <key>: the ${{ }} expression of the first `key:` line
wexpr() { sed -nE "s/^ *$1: \\\$\\{\\{ (.*) \\}\\} *\$/\\1/p" "$wf" | head -n1; }
# value <expression> <event> <mode input>: the expression evaluated the way
# GitHub does (&&/|| return an operand; '' is falsy, like in Python)
value() {
  python3 -I - "$1" "$2" "$3" <<'PY'
import re, sys
e, event, mode = sys.argv[1:]
if not re.fullmatch(r"[\s()=|&'\w.\[\]-]+", e): sys.exit("unsupported expression: " + e)
py = e.replace("&&", " and ").replace("||", " or ")
pr = "'37'" if event == "workflow_run" else "''"
if event == "workflow_run_nopr": event = "workflow_run"
py = py.replace("github.event.workflow_run.pull_requests[0].number", pr).replace("github.run_id", "'9001'")
py = py.replace("github.event_name", repr(event)).replace("inputs.mode", repr(mode))
py = re.sub(r"secrets\.(\w+)", r"'\1'", py)
if re.search(r"[A-Za-z_]\w*\.\w", re.sub(r"'[^']*'", "", py)): sys.exit("unknown context in: " + e)
print(eval(py, {"__builtins__": {}}))
PY
}

E_ENV="$(wexpr environment)"; E_MODE="$(wexpr MODE)"; E_SKIP="$(wexpr RULESETS_SKIP_BYPASS)"
E_ID="$(wexpr app-id)"; E_KEY="$(wexpr private-key)"; E_PERM="$(wexpr permission-administration)"
for v in E_ENV E_MODE E_SKIP E_ID E_KEY E_PERM; do [ -n "${!v}" ] || ko "no ${v#E_} expression in $wf"; done

# event mode-input | environment mode skip-bypass app-id private-key permission
while read -r ev in_mode want; do
  [ "$in_mode" = - ] && in_mode=""
  got="$(value "$E_ENV" "$ev" "$in_mode") $(value "$E_MODE" "$ev" "$in_mode") $(value "$E_SKIP" "$ev" "$in_mode") $(value "$E_ID" "$ev" "$in_mode") $(value "$E_KEY" "$ev" "$in_mode") $(value "$E_PERM" "$ev" "$in_mode")"
  if [ "$got" = "${want//,/ }" ]; then ok "$ev ${in_mode:--}: $got"; else ko "$ev ${in_mode:--}: got '$got', want '${want//,/ }'"; fi
done <<'TABLE'
push - rulesets,apply,0,RULESETS_APP_ID,RULESETS_APP_PRIVATE_KEY,write
workflow_dispatch apply rulesets,apply,0,RULESETS_APP_ID,RULESETS_APP_PRIVATE_KEY,write
workflow_run - rulesets-plan,plan,1,RULESETS_PLAN_APP_ID,RULESETS_PLAN_APP_PRIVATE_KEY,read
schedule - rulesets-plan,plan,1,RULESETS_PLAN_APP_ID,RULESETS_PLAN_APP_PRIVATE_KEY,read
workflow_dispatch plan rulesets-plan,plan,1,RULESETS_PLAN_APP_ID,RULESETS_PLAN_APP_PRIVATE_KEY,read
TABLE

# Every token, plan and apply alike, can read the gates-verify caller: the
# mint step is shared, so one literal line covers both.
mint="$(awk '/create-github-app-token@/{f=1} f&&/^      - name:/&&!/Mint/{exit} f' "$wf")"
if grep -qE '^ +permission-contents: read$' <<<"$mint"; then ok "the token can read contents (caller check)"; else ko "the mint step lacks permission-contents: read"; fi
if grep -q 'rc" -eq 4' "$wf" && grep -q '::error title=rulesets::a ruleset requires gates/verified' "$wf"; then ok "exit 4 is reported as an error"; else ko "no ::error for exit 4"; fi

# Concurrency: an apply waiting for its reviewer is never superseded by a
# plan (a pending run in a group replaces the older pending one).
E_GROUP="$(sed -nE 's/^  group: rulesets-\$\{\{ (.*) \}\} *$/\1/p' "$wf")"
[ -n "$E_GROUP" ] || ko "no concurrency group expression in $wf"
while read -r ev in_mode want; do
  [ "$in_mode" = - ] && in_mode=""
  got="rulesets-$(value "$E_GROUP" "$ev" "$in_mode")"
  if [ "$got" = "$want" ]; then ok "$ev ${in_mode:--}: group $got"; else ko "$ev ${in_mode:--}: group $got, want $want"; fi
done <<'TABLE'
push - rulesets-apply
workflow_dispatch apply rulesets-apply
workflow_run - rulesets-37
workflow_run_nopr - rulesets-9001
schedule - rulesets-plan
workflow_dispatch plan rulesets-plan
TABLE

# PR plans: workflow_run after `ci`, never pull_request_target (blocked by
# GitHub's default policy in public repositories).
on_block="$(sed -n '/^on:/,/^[a-z]/p' "$wf")"
if grep -q 'pull_request_target' <<<"$on_block"; then ko "rulesets.yml is triggered by pull_request_target"
else ok "rulesets.yml has no pull_request_target trigger"; fi
if grep -qE '^  workflow_run:' <<<"$on_block" && grep -qE "workflows: \[ci\]" <<<"$on_block" && grep -qE 'types: \[completed\]' <<<"$on_block"
then ok "rulesets.yml runs on workflow_run of ci, completed"; else ko "rulesets.yml has no workflow_run trigger on ci completed"; fi

# The plan job's guard, evaluated against workflow_run payloads.
guard="$(python3 -I - "$wf" <<'PY'
import sys
lines = open(sys.argv[1]).read().split("\n")
i = next(n for n, l in enumerate(lines) if l == "  rulesets:")
j = next(n for n in range(i, len(lines)) if lines[n].strip() == "if: >-")
out = []
for l in lines[j + 1:]:
    if not l.startswith("      "): break
    out.append(l.strip())
print(" ".join(out))
PY
)"
gval() { # gval <event> <wr_event> <conclusion> <head repo> <pr number or ''>
  python3 -I - "$guard" "$@" <<'PY'
import re, sys
e, event, wev, concl, repo, pr = sys.argv[1:]
ctx = {"github.event_name": event, "github.repository": "boonty-io/.github", "github.ref": "refs/heads/main",
       "inputs.mode": "", "github.event.workflow_run.event": wev, "github.event.workflow_run.conclusion": concl,
       "github.event.workflow_run.head_repository.full_name": repo,
       "github.event.workflow_run.pull_requests[0].number": pr or None}
def sub(m):
    k = m.group(0)
    if k not in ctx: sys.exit("unknown context in guard: " + k)
    return repr(ctx[k])
py = re.sub(r"(github|inputs)\.[\w.\[\]]+", sub, re.sub(r"'[^']*'", lambda m: m.group(0), e))
py = py.replace("&&", " and ").replace("||", " or ")
print("run" if eval(py, {"__builtins__": {}}) else "skip")
PY
}
if [ -z "$guard" ]; then ko "no job guard in $wf"; else
  while read -r ev wev concl repo pr want; do
    [ "$pr" = - ] && pr=""
    got="$(gval "$ev" "$wev" "$concl" "$repo" "$pr")"
    if [ "$got" = "$want" ]; then ok "guard $ev/$wev/$concl/$repo/${pr:-no-pr}: $got"; else ko "guard $ev/$wev/$concl/$repo/${pr:-no-pr}: got '$got', want '$want'"; fi
  done <<'TABLE'
workflow_run pull_request success boonty-io/.github 37 run
workflow_run pull_request failure boonty-io/.github 37 run
workflow_run pull_request cancelled boonty-io/.github 37 skip
workflow_run pull_request skipped boonty-io/.github 37 skip
workflow_run pull_request neutral boonty-io/.github 37 skip
workflow_run pull_request startup_failure boonty-io/.github 37 skip
workflow_run pull_request success someone/.github 37 skip
workflow_run pull_request success boonty-io/.github - skip
workflow_run push success boonty-io/.github - skip
workflow_run push success boonty-io/.github 37 skip
workflow_run merge_group success boonty-io/.github 37 skip
workflow_run merge_group success boonty-io/.github - skip
schedule - - - - run
push - - - - run
TABLE
fi

# No checkout takes a ref or another repository: the PR head is only ever
# fetched as data by the step tested below.
if grep -A6 'uses: actions/checkout' "$wf" | grep -qE '^ +(ref|repository):'; then ko "a checkout in $wf takes a ref or repository"
else ok "no checkout in $wf takes a ref or repository"; fi

# Only the secret-less report job may write commit statuses.
job() { awk -v j="  $1:" '$0==j{f=1;print;next} f&&/^  [a-z][a-z-]*:$/{exit} f' "$wf"; }
rep="$(job report)"; plan_job="$(job rulesets)"
if [ -n "$rep" ] && grep -qE '^ +statuses: write' <<<"$rep" && ! grep -q 'secrets\.' <<<"$rep" && ! grep -q 'actions/checkout' <<<"$rep" && ! grep -q 'environment:' <<<"$rep"
then ok "report job writes statuses with no secret, environment or checkout"; else ko "report job missing, or it has a secret, environment or checkout, or no statuses: write"; fi
if grep -q 'statuses: write' <<<"$plan_job"; then ko "the plan job can write statuses"; else ok "the plan job cannot write statuses"; fi
# The report job runs only after a plan that ran: never after a skipped
# (fork, cancelled ci) or cancelled plan, and never outside workflow_run.
rif="$(sed -nE 's/^    if: (.*)$/\1/p' <<<"$rep" | head -n1)"
while read -r ev res want; do
  got="$(python3 -I - "$rif" "$ev" "$res" <<'PY'
import re, sys
e, ev, res = sys.argv[1:]
if not re.fullmatch(r"[\s()=!|&'\w.]+", e): sys.exit("unsupported expression: " + e)
py = e.replace("always()", "True").replace("&&", " and ").replace("||", " or ")
py = py.replace("github.event_name", repr(ev)).replace("needs.rulesets.result", repr(res))
if re.search(r"[A-Za-z_]\w*\.\w", re.sub(r"'[^']*'", "", py)): sys.exit("unknown context in: " + e)
print("run" if eval(py, {"__builtins__": {}}) else "skip")
PY
)"
  if [ "$got" = "$want" ]; then ok "report $ev/$res: $got"; else ko "report $ev/$res: got '$got', want '$want'"; fi
done <<'TABLE'
workflow_run success run
workflow_run failure run
workflow_run skipped skip
workflow_run cancelled skip
schedule success skip
push success skip
TABLE
if grep -q 'rulesets/plan' <<<"$rep"; then ok "report posts the rulesets/plan context"; else ko "report does not post rulesets/plan"; fi

# The environment comparison runs on plans only; apply never touches them.
if grep -B12 -E 'scripts/environments\.sh plan' "$wf" | grep -qE "^ +if: .*&& env\.MODE == 'plan'( \}\})?$"; then ok "environments are compared on plans only"
else ko "the environments step is not guarded by env.MODE == 'plan'"; fi

# The PR-head step, run for real against a throwaway origin: it takes the
# head's rulesets/repos and rulesets/environments as data, and a head that
# lacks either one fails with an error. It never falls back to main's files.
step="$(python3 -I - "$wf" <<'PY'
import sys
lines = open(sys.argv[1]).read().split("\n")
i = next(n for n, l in enumerate(lines) if "name: Take the PR's ruleset and environment files" in l)
j = next(n for n in range(i, len(lines)) if lines[n].strip() == "run: |")
ind = len(lines[j]) - len(lines[j].lstrip()) + 2
out = []
for l in lines[j + 1:]:
    if l.strip() and len(l) - len(l.lstrip()) < ind: break
    out.append(l[ind:])
print("\n".join(out))
PY
)"
if [ -z "$step" ]; then ko "no PR-head step in $wf"; else
  T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
  export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
  g() { git -C "$1" -c user.name=t -c user.email=t@t "${@:2}"; }
  o="$T/origin"; git init -q -b main "$o"
  mkdir -p "$o/rulesets/repos" "$o/rulesets/environments"
  echo '["main"]' > "$o/rulesets/repos/a.json"; echo '["main"]' > "$o/rulesets/environments/.github.json"
  g "$o" add -A; g "$o" commit -q -m main
  head_with() { # head_with <branch> <shell run in the origin, from main>: prints the head sha
    g "$o" switch -q -C "$1" main; (cd "$o" && eval "$2"); g "$o" add -A; g "$o" commit -q --allow-empty -m "$1"
    g "$o" rev-parse HEAD; g "$o" switch -q main
  }
  take() { # take <sha>: run the step in a fresh clone of main; prints its rc
    rm -rf "$T/w"; git clone -q "file://$o" "$T/w"
    (cd "$T/w" && HEAD_SHA="$1" bash -c "$step") > "$T/step.out" 2>&1; echo $?
  }
  sha="$(head_with both 'echo "[\"head\"]" > rulesets/repos/a.json; echo "[\"head\"]" > rulesets/environments/.github.json; echo x > rulesets/repos/notes.txt')"
  rc="$(take "$sha")"
  if [ "$rc" = 0 ] && grep -q head "$T/w/rulesets/repos/a.json" && grep -q head "$T/w/rulesets/environments/.github.json" \
     && [ ! -e "$T/w/rulesets/repos/notes.txt" ]; then ok "PR head's ruleset and environment files are taken, non-JSON dropped"
  else ko "PR head's files not taken (rc=$rc)"; sed 's/^/    /' "$T/step.out"; fi
  for d in repos environments; do
    sha="$(head_with "no-$d" "git rm -rq rulesets/$d")"
    rc="$(take "$sha")"
    if [ "$rc" != 0 ] && grep -q "::error.*rulesets/$d" "$T/step.out"; then ok "a head without rulesets/$d fails its plan with an error"
    else ko "a head without rulesets/$d: rc=$rc, no error"; sed 's/^/    /' "$T/step.out"; fi
  done
fi

# No workflow lifts the hold on .github's own rulesets: only an owner, by
# hand, sets RULESETS_APPLY_SELF (docs/rulesets.md).
if grep -rlq 'RULESETS_APPLY_SELF' .github/workflows; then ko "a workflow sets RULESETS_APPLY_SELF: $(grep -rl 'RULESETS_APPLY_SELF' .github/workflows | tr '\n' ' ')"; else ok "no workflow sets RULESETS_APPLY_SELF"; fi

[ "$fail" -eq 0 ]
