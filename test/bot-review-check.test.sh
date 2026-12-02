#!/usr/bin/env bash
# Tests for scripts/bot-review-check.sh, with `gh` replaced by a stub on PATH.
# Run: test/bot-review-check.test.sh
#
# The stub answers the two reads the script makes: the GraphQL read of the
# PR (head, creation and last ready-for-review time, review threads) and the
# REST read of the Graphify check runs on the head. STUB_* variables shape
# the answers; STUB_*_FAIL=1 makes a read fail.
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
sut="$here/../scripts/bot-review-check.sh"
work="$(mktemp -d)"; trap 'rm -rf "$work"' EXIT
HEAD=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
NOW_ISO=2026-12-02T15:10:00Z
NOW=$(date -u -j -f %Y-%m-%dT%H:%M:%SZ "$NOW_ISO" +%s 2>/dev/null || date -u -d "$NOW_ISO" +%s)

mkdir -p "$work/bin"
cat > "$work/bin/gh" <<'STUB'
#!/usr/bin/env bash
case "$*" in
  "api graphql "*)
    [ "${STUB_GQL_FAIL:-}" = 1 ] && exit 1
    printf '{"data":{"repository":{"pullRequest":{"headRefOid":"%s","createdAt":"%s","commits":{"nodes":[{"commit":{"committedDate":"%s"}}]},"timelineItems":{"nodes":[%s]},"reviewThreads":{"totalCount":%s,"nodes":[%s]}}}}}\n' \
      "$STUB_HEAD" "${STUB_CREATED:-2026-12-02T14:00:00Z}" "${STUB_HEAD_AT:-2026-12-02T13:00:00Z}" "${STUB_READY:-}" "${STUB_THREADS_TOTAL:-0}" "${STUB_THREADS:-}" ;;
  "api repos/boonty-io/ai-config/commits/"*"/check-runs?check_name=Graphify&per_page=100")
    [ "${STUB_RUNS_FAIL:-}" = 1 ] && exit 1
    printf '{"total_count":0,"check_runs":[%s]}\n' "${STUB_RUNS:-}" ;;
  *) echo "stub gh: unexpected call: $*" >&2; exit 99 ;;
esac
STUB
chmod +x "$work/bin/gh"

ready() { printf '{"createdAt":"%s"}' "$1"; }
thread() { printf '{"isResolved":%s}' "$1"; }
run() { printf '{"status":"%s","app":{"slug":"%s"}}' "$1" "${2:-graphify-labs}"; }

fail=0; n=0
case_() { # <name> <want exit> <output substring> [VAR=value ...]
  n=$((n + 1)); local name="$1" want="$2" sub="$3"; shift 3
  local out rc=0
  out="$(env PATH="$work/bin:$PATH" STUB_HEAD="$HEAD" BOT_REVIEW_NOW="$NOW" "$@" "$sut" boonty-io/ai-config 1770 2>&1)" || rc=$?
  if [ "$rc" = "$want" ] && [[ "$out" == *"$sub"* ]]; then echo "✓ $name"
  else echo "✗ $name: want exit $want and '$sub', got exit $rc:"; printf '%s\n' "$out" | sed 's/^/    /'; fail=$((fail + 1)); fi
}

# Ready 30 min ago, Graphify done, no thread: passes.
case_ "review done, no thread" 0 "no unresolved review thread" \
  STUB_READY="$(ready 2026-12-02T14:40:00Z)" STUB_RUNS="$(run completed)"
# Every thread resolved: passes.
case_ "every thread resolved" 0 "no unresolved review thread" \
  STUB_READY="$(ready 2026-12-02T14:40:00Z)" STUB_RUNS="$(run completed)" \
  STUB_THREADS_TOTAL=2 STUB_THREADS="$(thread true),$(thread true)"
# ai-config#1770: threads posted while it sat in the queue.
case_ "an unresolved thread fails" 1 "1 unresolved review thread" \
  STUB_READY="$(ready 2026-12-02T14:40:00Z)" STUB_RUNS="$(run completed)" \
  STUB_THREADS_TOTAL=3 STUB_THREADS="$(thread true),$(thread false),$(thread true)"
# Graphify still reviewing the head.
case_ "Graphify check still running fails" 1 "Graphify is still reviewing" \
  STUB_READY="$(ready 2026-12-02T14:40:00Z)" STUB_RUNS="$(run in_progress)"
case_ "Graphify check queued fails" 1 "Graphify is still reviewing" \
  STUB_READY="$(ready 2026-12-02T14:40:00Z)" STUB_RUNS="$(run queued)"
# ai-config#1770 at gates-verify time: ready under 2 min, no Graphify run yet.
case_ "no Graphify run, ready under 10 min fails" 1 "no Graphify review yet" \
  STUB_READY="$(ready 2026-12-02T15:08:30Z)"
# Monthly cap used: no run ever comes, so after 10 min it passes.
case_ "no Graphify run, ready over 10 min passes" 0 "no Graphify check run" \
  STUB_READY="$(ready 2026-12-02T14:59:00Z)"
# Never a draft: the clock runs from the PR's creation.
case_ "never a draft, created under 10 min ago, no run fails" 1 "no Graphify review yet" \
  STUB_CREATED=2026-12-02T15:05:00Z
case_ "never a draft, created over 10 min ago, no run passes" 0 "no Graphify check run" \
  STUB_CREATED=2026-12-02T14:00:00Z
# The latest ready event counts: flipped back to draft and ready again.
case_ "the clock runs from the last ready event" 1 "no Graphify review yet" \
  STUB_READY="$(ready 2026-12-02T15:08:00Z)"
# A head pushed after ready restarts the window: Graphify reviews each new head.
case_ "a head newer than ready restarts the window" 1 "no Graphify review yet" \
  STUB_READY="$(ready 2026-12-02T14:00:00Z)" STUB_HEAD_AT=2026-12-02T15:07:00Z
case_ "an old head after an old ready passes" 0 "no Graphify check run" \
  STUB_READY="$(ready 2026-12-02T14:00:00Z)" STUB_HEAD_AT=2026-12-02T14:30:00Z
# A check named Graphify from another app does not count as Graphify's.
case_ "a same-named run from another app is ignored" 1 "no Graphify review yet" \
  STUB_READY="$(ready 2026-12-02T15:08:00Z)" STUB_RUNS="$(run completed github-actions)"
# More threads than one page: unreadable, so it fails.
case_ "more than 100 threads fails" 1 "could not read every review thread" \
  STUB_READY="$(ready 2026-12-02T14:40:00Z)" STUB_RUNS="$(run completed)" STUB_THREADS_TOTAL=101
# Reads that fail never pass.
case_ "GraphQL read fails" 1 "could not read #1770" STUB_GQL_FAIL=1
case_ "check-run read fails" 1 "could not read the Graphify check runs" \
  STUB_READY="$(ready 2026-12-02T14:40:00Z)" STUB_RUNS_FAIL=1
# Bad input.
n=$((n + 1))
out="$(env PATH="$work/bin:$PATH" "$sut" boonty-io/ai-config 'x;y' 2>&1)"; rc=$?
if [ "$rc" = 1 ] && [[ "$out" == *"not a PR number"* ]]; then echo "✓ a non-numeric PR number is refused"
else echo "✗ a non-numeric PR number is refused: exit $rc"; fail=$((fail + 1)); fi

# The reusable workflow judges only on merge_group and names the PR from the queue ref.
wf="$here/../.github/workflows/bot-review-check.yml"
for want in "if: github.event_name != 'merge_group'" "scripts/merge-group-target.sh \"\$HEAD_REF\" \"\$BASE_REF\"" "scripts/bot-review-check.sh \"\$GITHUB_REPOSITORY\" \"\$pr\""; do
  n=$((n + 1))
  if grep -qF "$want" "$wf"; then echo "✓ workflow has: $want"; else echo "✗ workflow lacks: $want"; fail=$((fail + 1)); fi
done

echo; echo "$((n - fail))/$n passed"
[ "$fail" -eq 0 ]
