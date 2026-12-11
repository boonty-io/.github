#!/usr/bin/env bash
# Decide what one scheduled claude-security scan files in the scanned repo.
#
# In (env):
#   VERDICT      the scan's $RUNNER_TEMP/claude-security-verdict, as text
#                (key=value lines: verdict, findings, critical, high, medium, low)
#   SCAN_RESULT  needs.scan.result: success, failure, cancelled or skipped
#   RUN_URL      the run whose job summary holds the report
#   DATE         YYYY-MM-DD, for the title
#   BODY_FILE    where to write the issue body when one is filed
# Out (stdout): exactly two lines, `file=true|false` and `title=<title>`.
#
# The verdict is data written by an agent run: every value is matched against
# a fixed pattern and never evaluated. Anything unexpected (a missing or
# repeated key, a non-integer count, verdict=fail with no findings, a scan
# that did not succeed) reads as "left no report", which is filed too: a
# silent quarter is worse than a noisy one.
#
# The issue carries counts and the run link only. The findings stay in the
# job summary (ai-config shared/43: no exploit detail in issues, titles or
# commits).
set -euo pipefail

: "${RUN_URL:?}" "${DATE:?}" "${BODY_FILE:?}"
[[ "$DATE" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]] || { echo "DATE is not YYYY-MM-DD" >&2; exit 2; }

declare -A v=()
ok=true
[ "${SCAN_RESULT:-}" = success ] || ok=false
while IFS= read -r line; do
  [ -n "$line" ] || continue
  if [[ "$line" =~ ^(verdict|findings|critical|high|medium|low)=(.*)$ ]]; then
    k="${BASH_REMATCH[1]}"; val="${BASH_REMATCH[2]}"
    [ -z "${v[$k]+x}" ] || ok=false
    v[$k]="$val"
  fi
done <<<"${VERDICT:-}"

for k in findings critical high medium low; do
  # No leading zero: bash arithmetic would read 08 as a bad octal and abort.
  [[ "${v[$k]:-}" =~ ^(0|[1-9][0-9]{0,5})$ ]] || ok=false
done
[[ "${v[verdict]:-}" =~ ^(pass|fail)$ ]] || ok=false
if $ok && [ "${v[verdict]}" = fail ] && [ "${v[findings]}" -eq 0 ]; then ok=false; fi
# The total must be the sum of the severity counts, or the title would misstate the scan.
if $ok && [ "${v[findings]}" -ne $((v[critical] + v[high] + v[medium] + v[low])) ]; then ok=false; fi

if ! $ok; then
  title="Security scan left no report, $DATE"
  cat >"$BODY_FILE" <<EOF
The scheduled claude-security scan of this repository left no complete verdict (it failed, timed out, was cancelled, or wrote a verdict this workflow could not read).

Run: $RUN_URL

Read the run's log, fix the cause, and start the scan again with **Run workflow**. Close this issue once a scan completes.
EOF
  printf 'file=true\ntitle=%s\n' "$title"
  exit 0
fi

if [ "${v[findings]}" -eq 0 ]; then
  printf 'file=false\ntitle=\n'
  exit 0
fi

title="Security scan: ${v[findings]} findings (${v[critical]} critical, ${v[high]} high, ${v[medium]} medium, ${v[low]} low), $DATE"
cat >"$BODY_FILE" <<EOF
The scheduled claude-security scan reported ${v[findings]} findings: ${v[critical]} critical, ${v[high]} high, ${v[medium]} medium, ${v[low]} low.

Report: the job summary of $RUN_URL

Triage each finding there. Keep each finding's detail out of this issue, its comments, branch names, commits and PR text (ai-config shared/43): open a fix PR that says \`Refs:\` this issue, and close this issue once every finding is fixed in production or judged a false positive.
EOF
printf 'file=true\ntitle=%s\n' "$title"
