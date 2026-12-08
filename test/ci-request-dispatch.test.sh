#!/usr/bin/env bash
# Runs the "Dispatch the suites" step of .github/workflows/ci-request.yml against a
# fake `gh`, to check which suites it dispatches on a head that already ran.
# Needs bash 4+, jq and python3 with PyYAML, as on ubuntu-latest.
# Run: test/ci-request-dispatch.test.sh
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
root="$here/.."
work="$(mktemp -d)"; trap 'rm -rf "$work"' EXIT
fail=0; n=0
python3 -c 'import yaml' 2>/dev/null || { echo "✗ needs python3 with PyYAML (pip install pyyaml)"; exit 1; }
ok() { n=$((n + 1)); echo "✓ $1"; }
ko() { n=$((n + 1)); echo "✗ $1"; fail=$((fail + 1)); }

python3 - "$root/.github/workflows/ci-request.yml" "$work/step.sh" <<'PY'
import sys, yaml
steps = yaml.safe_load(open(sys.argv[1]))["jobs"]["request"]["steps"]
step = next(s for s in steps if s.get("name") == "Dispatch the suites")
open(sys.argv[2], "w").write(step["run"])
PY

# Fake gh: `api .../workflows/<wf>/runs...` answers $RUNS_DIR/<wf>.json (or fails when absent),
# `workflow run <wf>` and `pr comment --body-file <f>` are logged.
mkdir -p "$work/bin"
cat > "$work/bin/gh" <<'SH'
#!/usr/bin/env bash
case "$1 $2" in
  "api "*) echo "api-token $GH_TOKEN" >> "$GH_LOG"
           wf="$(printf '%s' "$2" | sed -n 's#.*/actions/workflows/\([^/]*\)/runs.*#\1#p')"
           [ -r "$RUNS_DIR/$wf.json" ] || exit 1; cat "$RUNS_DIR/$wf.json" ;;
  "workflow run") echo "dispatch $3" >> "$GH_LOG"; echo "token $3 $GH_TOKEN" >> "$GH_LOG" ;;
  "pr comment") while [ $# -gt 0 ]; do [ "$1" = --body-file ] && { echo "comment"; cat "$2"; } >> "$GH_LOG"; shift; done ;;
  *) echo "unexpected gh $*" >> "$GH_LOG"; exit 3 ;;
esac
SH
chmod +x "$work/bin/gh"

# case <name> <force> <a.yml fixture|-> <b.yml fixture|-> — runs the step in a fresh dir
run_case() {
  local d="$work/$1"; mkdir -p "$d/runs" "$d/ws/scripts"; : > "$d/log"; : > "$d/ghout"
  cp "$root/scripts/ci-request-already-ran.sh" "$d/ws/scripts/"
  [ "$3" = - ] || cp "$here/fixtures/runs/$3" "$d/runs/a.yml.json"
  [ "$4" = - ] || cp "$here/fixtures/runs/$4" "$d/runs/b.yml.json"
  (cd "$d/ws" && env PATH="$work/bin:$PATH" GH_TOKEN=job DISPATCH_TOKEN="${DTOKEN:-}" HAS_DISPATCH_APP="${HAS_APP:-false}" RUNS_DIR="$d/runs" GH_LOG="$d/log" GITHUB_REPOSITORY=o/r \
    PR=9 HEAD_REF=feat/x HEAD_SHA=abcdef1234567 BASE=main DEFAULT_WORKFLOWS="${DEFAULTS:-a.yml,b.yml}" OVERRIDE_WORKFLOWS= GITHUB_OUTPUT="$d/ghout" \
    FORCE="$2" COMMAND=/ci ONLY="${ONLY:-}" AI_CONFIG_ONLY_WORKFLOWS="${AOW:-}" bash -e "$work/step.sh" >"$d/out" 2>&1) || echo "exit $?" >> "$d/log"
  LOG="$(cat "$d/log")"; OUT="$(cat "$d/ghout")"
}
has() { printf '%s\n' "$LOG" | grep -qxF -- "$1"; }
hasnt() { ! printf '%s\n' "$LOG" | grep -qF -- "$1"; }

run_case fresh false none.json none.json
if has 'dispatch a.yml' && has 'dispatch b.yml' && hasnt comment; then ok "new head: both suites dispatched, no comment"; else ko "new head: $LOG"; fi

run_case one-passed false passed.json failed.json
if hasnt 'dispatch a.yml' && has 'dispatch b.yml' && has comment && printf '%s' "$LOG" | grep -q 'a.yml`: passed on this commit, https://github.com/o/r/actions/runs/4'; then
  ok "a passed, b failed: only b dispatched, comment links a's run"; else ko "one passed: $LOG"; fi

run_case running false running.json passed.json
if hasnt dispatch && has comment && printf '%s' "$LOG" | grep -q '/ci force'; then ok "running and passed: nothing dispatched, comment says how to force"; else ko "running: $LOG"; fi

run_case forced true passed.json running.json
if has 'dispatch a.yml' && has 'dispatch b.yml' && hasnt comment; then ok "/ci force: both dispatched over a pass and a running run"; else ko "forced: $LOG"; fi

run_case api-down false - -
if has 'dispatch a.yml' && has 'dispatch b.yml'; then ok "runs API unreadable: both dispatched"; else ko "api-down: $LOG"; fi

# An ai-config-only head dispatches only the workflows the caller named for it,
# and hands the head sha to ci-hint (output ai_config_only_sha) only then.
sha_out() { printf '%s\n' "$OUT" | grep -qxF 'ai_config_only_sha=abcdef1234567'; }
V=a.yml,ai-config-verify.yml
DEFAULTS=$V ONLY=true AOW=ai-config-verify.yml run_case ai-config-only false none.json none.json
if hasnt 'dispatch a.yml' && has 'dispatch ai-config-verify.yml' && sha_out; then ok "ai-config-only head: only the named subset dispatched, sha handed on"; else ko "ai-config-only: $LOG / $OUT"; fi
DEFAULTS=$V ONLY=false AOW=ai-config-verify.yml run_case not-only false none.json none.json
if has 'dispatch a.yml' && has 'dispatch ai-config-verify.yml' && ! sha_out; then ok "classifier says no: every suite dispatched, no sha"; else ko "not-only: $LOG / $OUT"; fi
DEFAULTS=$V ONLY= AOW=ai-config-verify.yml run_case unclassified false none.json none.json
if has 'dispatch a.yml' && has 'dispatch ai-config-verify.yml' && ! sha_out; then ok "no classification (step skipped): every suite dispatched, no sha"; else ko "unclassified: $LOG / $OUT"; fi
ONLY=true AOW=b.yml run_case no-verify false none.json none.json
if has 'dispatch a.yml' && has 'dispatch b.yml' && ! sha_out; then ok "subset without ai-config-verify.yml: every suite dispatched, no sha"; else ko "no-verify: $LOG / $OUT"; fi
DEFAULTS=a.yml,Security.yml,ai-config-verify.yml ONLY=true AOW=ai-config-verify.yml run_case deny false none.json none.json
if has 'dispatch a.yml' && has 'dispatch Security.yml' && has 'dispatch ai-config-verify.yml' && ! sha_out; then ok "a security suite would be skipped: every suite dispatched, no sha"; else ko "deny: $LOG / $OUT"; fi
for w in dependency-review.yml trivy.yml snyk.yml sast.yml osv-scanner.yml sonar.yml; do
  DEFAULTS=a.yml,$w,ai-config-verify.yml ONLY=true AOW=ai-config-verify.yml run_case "deny-$w" false none.json none.json
  if has "dispatch $w" && has 'dispatch a.yml' && ! sha_out; then ok "$w would be skipped: every suite dispatched, no sha"; else ko "deny $w: $LOG / $OUT"; fi
done
DEFAULTS=$V ONLY=true AOW=ai-config-verify.yml,c.yml run_case not-listed false none.json none.json
if hasnt dispatch && grep -q "not one of the dispatchable" "$work/not-listed/out" && ! sha_out; then ok "subset names an unlisted workflow: refused, nothing dispatched"; else ko "not-listed: $LOG"; fi

# Dispatches made with the job's GITHUB_TOKEN raise no workflow_run, so a suite
# chained on one (the device suite) never starts (boonty-io/.github#74). With the
# caller's App, `gh workflow run` alone uses its token; reads and comments keep
# the job token.
DTOKEN=app run_case app-token false passed.json none.json
if has 'token b.yml app' && hasnt 'token b.yml job' && has 'api-token job' && hasnt 'api-token app' && has comment; then
  ok "App token: dispatch uses it, API reads and the comment keep the job token"; else ko "app-token: $LOG"; fi
run_case no-app-token false none.json none.json
if has 'token a.yml job' && has 'token b.yml job'; then ok "no App: dispatch falls back to the job token"; else ko "no-app-token: $LOG"; fi
# The caller passed the App but no token came out: fail rather than fall back to the
# job token, which would dispatch fine and silently start no chained suite again.
HAS_APP=true run_case app-no-token false none.json none.json
if hasnt dispatch && grep -q "::error" "$work/app-no-token/out" && printf '%s\n' "$LOG" | grep -q '^exit '; then
  ok "App passed but no token: refused, nothing dispatched"; else ko "app-no-token: $LOG"; fi
HAS_APP=true DTOKEN=app run_case app-and-token false none.json none.json
if has 'token a.yml app' && has 'token b.yml app'; then ok "App passed and token minted: both dispatched with it"; else ko "app-and-token: $LOG"; fi
if python3 "$here/ci-request-app-step.py" "$root/.github/workflows/ci-request.yml"; then
  ok "App step: actions:write only, this repo only, optional secrets, job token kept for the rest"; else ko "App step shape"; fi

echo; echo "$((n - fail))/$n passed"
[ "$fail" -eq 0 ]
