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

# Fake gh: `pr view` answers a ready same-repo PR; `api .../statuses` (GET) applies the step's own
# --jq to the JSON in $STATUSES; `api -X POST .../statuses/...` logs the context it would set to pending.
mkdir -p "$work/bin"
cat > "$work/bin/gh" <<'SH'
#!/usr/bin/env bash
case "$1 $2" in
  "pr view") echo '{"headRefOid":"abc123","headRefName":"feat/x","isCrossRepository":false,"isDraft":false}' ;;
  "api -X") st=; for a in "$@"; do case "$a" in state=*) st="${a#state=}" ;; context=*) echo "$st ${a#context=}" >> "$GH_LOG" ;; description=*) echo "desc ${a#description=}" >> "$GH_LOG" ;; esac; done ;;
  "api "*) q=; while [ $# -gt 0 ]; do [ "$1" = --jq ] && q="$2"; shift; done
           printf '%s' "$STATUSES" | jq -r "$q" ;;
  *) echo "unexpected gh $*" >> "$GH_LOG"; exit 3 ;;
esac
SH
chmod +x "$work/bin/gh"

OLD=2026-11-03T20:00:00Z
SKIP='Skipped: only ai-config-owned files changed'
# ci/a passed, ci/b failed, ci/c carries the "not run" hint, ci/d nothing, ci/s an earlier ai-config-only skip.
ROWS='[{"context":"ci/a","created_at":"'$OLD'","description":"passed (workflow_dispatch)","state":"success"},{"context":"ci/b","created_at":"'$OLD'","description":"failed (workflow_dispatch)","state":"failure"},{"context":"ci/c","created_at":"'$OLD'","description":"Not run yet: add the ci:run label or comment /ci","state":"pending"},{"context":"ci/s","created_at":"'$OLD'","description":"'"$SKIP"'","state":"success"}]'
# run_case <name> <source> <force> ; env: WF (a `/ci <workflows>` override), OSHA (ci-request's
# ai_config_only_sha; the fake PR head is abc123), AOC (ai-config-only-contexts)
run_case() {
  local d="$work/$1"; mkdir -p "$d/ws/scripts"; : > "$d/log"
  cp "$root/scripts/ci-hint-should-post.sh" "$d/ws/scripts/"
  (cd "$d/ws" && env PATH="$work/bin:$PATH" GH_LOG="$d/log" GITHUB_REPOSITORY=o/r STATUSES="$ROWS" \
    GO=true SOURCE="$2" FORCE="$3" WORKFLOWS="${WF:-}" PR=9 STARTED=2026-11-03T21:00:00Z CONTEXTS="${CTX:-ci/a,ci/b,ci/c,ci/d,ci/s}" LABEL=ci:run COMMAND=/ci \
    DOCS=https://example.invalid ONLY_SHA="${OSHA:-}" AI_CONFIG_ONLY_CONTEXTS="${AOC:-}" bash -e "$work/step.sh" >"$d/out" 2>&1) || echo "exit $?" >> "$d/log"
  LOG="$(cat "$d/log")"
}
has() { printf '%s\n' "$LOG" | grep -qxF -- "$1"; }
no_success() { ! printf '%s\n' "$LOG" | grep -q '^success'; }

run_case label label false
if ! has 'pending ci/a' && ! has 'pending ci/b' && has 'pending ci/c'; then ok "label: both verdicts left alone, the unrun context set to running"; else ko "label: $LOG"; fi
run_case force comment true
if has 'pending ci/a' && has 'pending ci/b' && has 'pending ci/c' && has 'pending ci/s'; then ok "/ci force: all set to running, an ai-config-only skip included"; else ko "force: $LOG"; fi

# ai-config-only, confirmed: ci-request narrowed the dispatch for this very head.
OSHA=abc123 AOC=ci/b,ci/c,ci/s run_case only label false
if ! has 'success ci/a' && ! has 'pending ci/a' && ! has 'success ci/b' && has 'success ci/c' && has 'pending ci/d' && ! has 'pending ci/s' && ! has 'success ci/s'; then
  ok "confirmed: unrun listed context set to success, verdicts and the earlier skip kept, unlisted one running"; else ko "only: $LOG"; fi
# Not confirmed: ci-request did not narrow (no sha), or narrowed for a head that has since moved.
OSHA= AOC=ci/b,ci/c,ci/s run_case not-narrowed label false
if no_success && has 'pending ci/c' && has 'pending ci/s'; then ok "no sha from ci-request: no success, the stale skip reset to running"; else ko "not-narrowed: $LOG"; fi
OSHA=fff999 AOC=ci/b,ci/c,ci/s run_case moved label false
if no_success && has 'pending ci/c' && has 'pending ci/s'; then ok "head moved since ci-request classified: no success, the stale skip reset"; else ko "moved: $LOG"; fi
OSHA=abc123 AOC=ci/b,ci/c,ci/s run_case forced-only comment true
if no_success && has 'pending ci/s'; then ok "/ci force: no success even with a sha, the skip reset"; else ko "forced-only: $LOG"; fi
# A `/ci <workflows>` re-run touches nothing but the stale skips, which go back to "not run".
WF=a.yml OSHA=abc123 AOC=ci/c,ci/s run_case partial comment false
if no_success && has 'pending ci/s' && ! has 'pending ci/c' && ! has 'pending ci/d' && printf '%s' "$LOG" | grep -q '^desc Not run yet:'; then
  ok "/ci a.yml: only the stale skip reset, to \"Not run yet\""; else ko "partial: $LOG"; fi
# "ready" never dispatches a head that already ran, so its skips stay.
OSHA= AOC=ci/c,ci/s run_case ready ready false
if no_success && ! has 'pending ci/s'; then ok "ready on a head that already ran: the skip is kept"; else ko "ready: $LOG"; fi
# A security, audit, secret-scan or verify context may never be skipped: then nothing is.
for bad in ci/dependency-audit ci/Security ci/verify ci/ai-config ci/secret-scan; do
  OSHA=abc123 AOC=ci/c,$bad CTX=ci/c,$bad run_case "deny-${bad#ci/}" label false
  if no_success && has 'pending ci/c'; then ok "deny $bad listed: no success at all"; else ko "deny $bad: $LOG"; fi
done

echo; echo "$((n - fail))/$n passed"
[ "$fail" -eq 0 ]
