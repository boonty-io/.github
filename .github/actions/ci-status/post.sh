#!/usr/bin/env bash
# Posts the suite verdict as a commit status (see action.yml). Retries an empty
# response, a 5xx, a 429 or a request that returned no status line, with
# backoff, and fails with the HTTP status code (boonty-io/.github#56).
set -uo pipefail
sha="$GITHUB_SHA"
state=failure
desc="$DESCRIPTION"
if [ -n "$HEAD_SHA" ] && [ "$HEAD_SHA" != "$sha" ]; then
  desc="requested for ${HEAD_SHA:0:7} but ran on ${sha:0:7} — the branch moved, request again"
elif [ "$JOB_STATUS" = "success" ]; then
  state=success
  desc="${desc:-passed} (${GITHUB_EVENT_NAME})"
else
  desc="${desc:-verdict job ended ${JOB_STATUS}} (${GITHUB_EVENT_NAME})"
fi
echo "posting ${CONTEXT} ${state} to ${sha:0:7} (${GITHUB_EVENT_NAME})"
read -r -a waits <<< "${CI_STATUS_BACKOFF:-2 5 10}"
for try in 0 1 2 3; do
  out="$(gh api --include --method POST "repos/${GITHUB_REPOSITORY}/statuses/${sha}" \
    -f "state=${state}" \
    -f "context=${CONTEXT}" \
    -f "description=${desc:0:140}" \
    -f "target_url=${GITHUB_SERVER_URL}/${GITHUB_REPOSITORY}/actions/runs/${GITHUB_RUN_ID}" 2>&1)"
  # The first HTTP/ line, wherever it is: stderr is in $out too, for the error line.
  code="$(printf '%s\n' "$out" | grep -m1 '^HTTP/' | sed -n 's/^HTTP\/[0-9.]* \([0-9][0-9][0-9]\).*/\1/p')"
  case "$code" in
    2??) echo "${CONTEXT} → ${state} on ${sha:0:7}"; exit 0 ;;
    4??) [ "$code" = 429 ] || { echo "::error::posting ${CONTEXT} failed: HTTP ${code}"; printf '%s\n' "$out" | tail -1; exit 1; } ;;
  esac
  [ "$try" = 3 ] && break
  echo "posting ${CONTEXT}: HTTP ${code:-none}, retrying in ${waits[$try]:-0}s"
  sleep "${waits[$try]:-0}"
done
echo "::error::posting ${CONTEXT} failed after 4 tries: HTTP ${code:-none (no response)}"
exit 1
