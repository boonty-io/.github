#!/usr/bin/env bash
# Runs the "Post the pending lines" step of .github/workflows/ci-hint.yml against a
# fake `gh`: on a label or `/ci`, a context that already carries a verdict keeps it
# (ci-request.yml may not dispatch that suite again), unless `/ci force`.
# Needs bash 4+, jq and python3 with PyYAML, as on ubuntu-latest.
# Run: test/ci-hint-post.test.sh
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
root="$here/.."
work="$(mktemp -d)"; trap 'rm -rf "$work"' EXIT
fail=0; n=0
ok() { n=$((n + 1)); echo "✓ $1"; }
ko() { n=$((n + 1)); echo "✗ $1"; fail=$((fail + 1)); }

python3 - "$root/.github/workflows/ci-hint.yml" "$work/step.sh" <<'PY'
import sys, yaml
steps = yaml.safe_load(open(sys.argv[1]))["jobs"]["hint"]["steps"]
step = next(s for s in steps if s.get("name") == "Post the pending lines")
open(sys.argv[2], "w").write(step["run"])
PY

# Fake gh: `pr view` answers a ready same-repo PR (head abc123, or $HEAD2 from its second call on);
# `api .../statuses` (GET) applies the step's own --jq to the JSON in $STATUSES (or $STATUSES2 from
# its second call on: what a concurrent run posted meanwhile); `api -X POST .../statuses/...` logs
# the state, context and description it would set.
mkdir -p "$work/bin"
cat > "$work/bin/gh" <<'SH'
#!/usr/bin/env bash
case "$1 $2" in
  "pr view") echo x >> "$GH_LOG.pv"; h=abc123; [ -z "${HEAD2:-}" ] || [ "$(wc -l < "$GH_LOG.pv")" -lt 2 ] || h="$HEAD2"
             q=.; while [ $# -gt 0 ]; do [ "$1" = --jq ] && q="$2"; shift; done
             echo '{"headRefOid":"'"$h"'","headRefName":"feat/x","isCrossRepository":false,"isDraft":false}' | jq -r "$q" ;;
  "api -X") st=; for a in "$@"; do case "$a" in state=*) st="${a#state=}" ;; context=*) echo "$st ${a#context=}" >> "$GH_LOG" ;; description=*) echo "desc ${a#description=}" >> "$GH_LOG" ;; esac; done ;;
  "api "*) q=; while [ $# -gt 0 ]; do [ "$1" = --jq ] && q="$2"; shift; done
           echo x >> "$GH_LOG.st"; j="$STATUSES"; [ -z "${STATUSES2:-}" ] || [ "$(wc -l < "$GH_LOG.st")" -lt 2 ] || j="$STATUSES2"
           printf '%s' "$j" | jq -r "$q" ;;
  *) echo "unexpected gh $*" >> "$GH_LOG"; exit 3 ;;
esac
SH
chmod +x "$work/bin/gh"

OLD=2026-11-03T20:00:00Z
SKIP='Skipped: only ai-config-owned files changed'
# ci/build passed, ci/unit failed, ci/e2e carries the "not run" hint, ci/legacy nothing, ci/tests an earlier ai-config-only skip.
ROWS='[{"context":"ci/build","created_at":"'$OLD'","description":"passed (workflow_dispatch)","state":"success"},{"context":"ci/unit","created_at":"'$OLD'","description":"failed (workflow_dispatch)","state":"failure"},{"context":"ci/e2e","created_at":"'$OLD'","description":"Not run yet: add the ci:run label or comment /ci","state":"pending"},{"context":"ci/tests","created_at":"'$OLD'","description":"'"$SKIP"'","state":"success"}]'
# run_case <name> <source> <force> ; env: WF (a `/ci <workflows>` override), OSHA (ci-request's
# ai_config_only_sha; the fake PR head is abc123), AOC (ai-config-only-contexts)
run_case() {
  local d="$work/$1"; mkdir -p "$d/ws/scripts"; : > "$d/log"; rm -f "$d/log.pv" "$d/log.st"
  cp "$root/scripts/ci-hint-should-post.sh" "$d/ws/scripts/"
  (cd "$d/ws" && env PATH="$work/bin:$PATH" GH_LOG="$d/log" GITHUB_REPOSITORY=o/r STATUSES="$ROWS" \
    GO=true SOURCE="$2" FORCE="$3" WORKFLOWS="${WF:-}" PR=9 STARTED=2026-11-03T21:00:00Z CONTEXTS="${CTX:-ci/build,ci/unit,ci/e2e,ci/legacy,ci/tests}" LABEL=ci:run COMMAND=/ci \
    DOCS=https://example.invalid ONLY_SHA="${OSHA:-}" AI_CONFIG_ONLY_CONTEXTS="${AOC:-}" bash -e "$work/step.sh" >"$d/out" 2>&1) || echo "exit $?" >> "$d/log"
  LOG="$(cat "$d/log")"
}
has() { printf '%s\n' "$LOG" | grep -qxF -- "$1"; }
no_success() { ! printf '%s\n' "$LOG" | grep -q '^success'; }

run_case label label false
if ! has 'pending ci/build' && ! has 'pending ci/unit' && has 'pending ci/e2e'; then ok "label: both verdicts left alone, the unrun context set to running"; else ko "label: $LOG"; fi
run_case force comment true
if has 'pending ci/build' && has 'pending ci/unit' && has 'pending ci/e2e' && has 'pending ci/tests'; then ok "/ci force: all set to running, an ai-config-only skip included"; else ko "force: $LOG"; fi

# ai-config-only, confirmed: ci-request narrowed the dispatch for this very head.
OSHA=abc123 AOC=ci/unit,ci/e2e,ci/tests run_case only label false
if ! has 'success ci/build' && ! has 'pending ci/build' && ! has 'success ci/unit' && has 'success ci/e2e' && has 'pending ci/legacy' && ! has 'pending ci/tests' && ! has 'success ci/tests'; then
  ok "confirmed: unrun listed context set to success, verdicts and the earlier skip kept, unlisted one running"; else ko "only: $LOG"; fi
# Not confirmed: ci-request did not narrow (no sha), or narrowed for a head that has since moved.
OSHA= AOC=ci/unit,ci/e2e,ci/tests run_case not-narrowed label false
if no_success && has 'pending ci/e2e' && has 'pending ci/tests'; then ok "no sha from ci-request: no success, the stale skip reset to running"; else ko "not-narrowed: $LOG"; fi
OSHA=fff999 AOC=ci/unit,ci/e2e,ci/tests run_case moved label false
if no_success && has 'pending ci/e2e' && has 'pending ci/tests'; then ok "head moved since ci-request classified: no success, the stale skip reset"; else ko "moved: $LOG"; fi
OSHA=abc123 AOC=ci/unit,ci/e2e,ci/tests run_case forced-only comment true
if no_success && has 'pending ci/tests'; then ok "/ci force: no success even with a sha, the skip reset"; else ko "forced-only: $LOG"; fi
# A `/ci <workflows>` re-run touches nothing but the stale skips, which go back to "not run".
WF=a.yml OSHA=abc123 AOC=ci/e2e,ci/tests run_case partial comment false
if no_success && has 'pending ci/tests' && ! has 'pending ci/e2e' && ! has 'pending ci/legacy' && printf '%s' "$LOG" | grep -q '^desc Not run yet:'; then
  ok "/ci a.yml: only the stale skip reset, to \"Not run yet\""; else ko "partial: $LOG"; fi
# "ready" never dispatches a head that already ran, so its skips stay.
OSHA= AOC=ci/e2e,ci/tests run_case ready ready false
if no_success && ! has 'pending ci/tests'; then ok "ready on a head that already ran: the skip is kept"; else ko "ready: $LOG"; fi
# A security, audit, secret-scan or verify context may never be skipped: then nothing is.
# ai-config-only-contexts is an allowlist: every entry must be ci/<kind>, kind one of unit, integration,
# e2e, build, legacy, preview, tests, checks. Anything else voids the skip (the verify context included).
for bad in ci/dependency-audit ci/Security ci/verify ci/ai-config ci/secret-scan ci/dependency-review \
  ci/trivy ci/snyk ci/sast ci/osv ci/sonar ci/docs ci/e2e-security tests; do
  OSHA=abc123 AOC=ci/e2e,$bad CTX=ci/e2e,$bad run_case "deny-${bad#ci/}" label false
  if no_success && has 'pending ci/e2e'; then ok "deny $bad listed: no success at all"; else ko "deny $bad: $LOG"; fi
done

# Ordering: a faster `/ci force` or label run on the same head reset the line between this run's
# first read and its POST, or the head moved meanwhile. The success is not posted.
LATER=2026-11-03T21:00:05Z
RESET='[{"context":"ci/e2e","created_at":"'$LATER'","description":"Requested: running (see the runs on this branch)","state":"pending"},{"context":"ci/build","created_at":"'$OLD'","description":"passed (workflow_dispatch)","state":"success"}]'
STATUSES2="$RESET" OSHA=abc123 AOC=ci/e2e,ci/legacy CTX=ci/build,ci/e2e,ci/legacy run_case race-reset label false
if ! has 'success ci/e2e' && has 'success ci/legacy'; then ok "a concurrent reset of ci/e2e lands first: ci/e2e not set to success, the untouched ci/legacy is"; else ko "race-reset: $LOG"; fi
HEAD2=def456 OSHA=abc123 AOC=ci/e2e,ci/legacy CTX=ci/build,ci/e2e,ci/legacy run_case race-head label false
if no_success; then ok "the head moves between the first read and the POST: no success"; else ko "race-head: $LOG"; fi

echo; echo "$((n - fail))/$n passed"
[ "$fail" -eq 0 ]
