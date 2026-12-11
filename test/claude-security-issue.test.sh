#!/usr/bin/env bash
# Tests for scripts/claude-security-issue.sh: what one scheduled scan files.
# Run: test/claude-security-issue.test.sh
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
sut="$here/../scripts/claude-security-issue.sh"
work="$(mktemp -d)"; trap 'rm -rf "$work"' EXIT
fail=0; n=0
RUN=https://github.com/boonty-io/api-pos/actions/runs/1

# decide <verdict text> <scan result> → sets out, rc, body
decide() {
  rm -f "$work/body.md"
  out="$(VERDICT="$1" SCAN_RESULT="$2" RUN_URL="$RUN" DATE=2026-12-11 BODY_FILE="$work/body.md" "$sut" 2>"$work/err")"; rc=$?
  body="$(cat "$work/body.md" 2>/dev/null || true)"
}
check() { # <name> <condition result 0|1>
  n=$((n + 1))
  if [ "$2" = 0 ]; then echo "✓ $1"; else echo "✗ $1"; echo "    out: $out"; echo "    body: $body"; fail=$((fail + 1)); fi
}
has() { grep -qxF "$1" <<<"$out"; }

V_FIND=$'verdict=fail\nfindings=3\ncritical=0\nhigh=1\nmedium=2\nlow=0'
decide "$V_FIND" success
has 'file=true'; check "findings file an issue" $?
has 'title=Security scan: 3 findings (0 critical, 1 high, 2 medium, 0 low), 2026-12-11'; check "title gives counts only" $?
grep -qF "$RUN" <<<"$body"; check "body links the run" $?
[ "$rc" = 0 ]; check "exit 0 on a decision" $?

V_CLEAN=$'verdict=pass\nfindings=0\ncritical=0\nhigh=0\nmedium=0\nlow=0'
decide "$V_CLEAN" success
has 'file=false'; check "a clean pass files nothing" $?
[ ! -s "$work/body.md" ]; check "a clean pass writes no body" $?

decide "" success
has 'file=true' && has 'title=Security scan left no report, 2026-12-11'; check "no verdict files a no-report issue" $?

decide "$V_CLEAN" failure
has 'title=Security scan left no report, 2026-12-11'; check "a failed scan is no report, whatever its verdict says" $?

decide "$V_CLEAN" cancelled
has 'title=Security scan left no report, 2026-12-11'; check "a cancelled or timed-out scan is no report" $?

# A clean verdict with findings=0 but verdict=fail is not clean.
decide $'verdict=fail\nfindings=0\ncritical=0\nhigh=0\nmedium=0\nlow=0' success
has 'title=Security scan left no report, 2026-12-11'; check "verdict fail with zero findings is not read as clean" $?

decide $'verdict=clean\nfindings=0\ncritical=0\nhigh=0\nmedium=0\nlow=0' success
has 'title=Security scan left no report, 2026-12-11'; check "a verdict other than pass or fail is no report, not a silent clean" $?

decide $'verdict=pass\nfindings=2\ncritical=0\nhigh=0\nmedium=1\nlow=1' success
has 'title=Security scan: 2 findings (0 critical, 0 high, 1 medium, 1 low), 2026-12-11'; check "findings under a pass verdict still file" $?

decide "$V_FIND" failure
has 'title=Security scan left no report, 2026-12-11'; check "a failed scan with counts is no report: its counts are not a complete scan" $?

# Hostile or malformed values never reach the title or run.
decide $'verdict=fail\nfindings=3$(touch '"$work"$'/pwned)\ncritical=0\nhigh=1\nmedium=2\nlow=0' success
[ ! -e "$work/pwned" ] && has 'title=Security scan left no report, 2026-12-11'; check "a non-integer count is no report and is not evaluated" $?

decide $'verdict=pass\nfindings=0\ncritical=0\nhigh=3\nmedium=0\nlow=0' success
has 'title=Security scan left no report, 2026-12-11'; check "a total that is not the sum of the severity counts is no report" $?

decide $'verdict=fail\nfindings=08\ncritical=0\nhigh=08\nmedium=0\nlow=0' success
[ "$rc" = 0 ] && has 'title=Security scan left no report, 2026-12-11'; check "a count with a leading zero is no report, not a crash" $?

decide $'verdict=fail\nfindings=3\ncritical=0\nhigh=1\nmedium=2' success
has 'title=Security scan left no report, 2026-12-11'; check "a missing count is no report" $?

decide $'verdict=fail\nfindings=2\ncritical=0\ncritical=0\nhigh=1\nmedium=1\nlow=0' success
has 'title=Security scan left no report, 2026-12-11'; check "a repeated key is no report" $?

decide $'verdict=fail\nfindings=3\ncritical=0\nhigh=1\nmedium=2\nlow=0\ntitle=pwned' success
! grep -q '^title=pwned' <<<"$out" && [ "$(grep -c '^title=' <<<"$out")" = 1 ]; check "an extra line cannot inject an output" $?

decide "$V_FIND" success
[ "$(grep -c . <<<"$out")" = 2 ]; check "stdout is exactly file= and title=" $?
! grep -qiE 'cwe|exploit|payload' <<<"$body"; check "body carries no finding detail" $?

echo "$((n - fail))/$n passed"
[ "$fail" = 0 ]
