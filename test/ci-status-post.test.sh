#!/usr/bin/env bash
# Tests for .github/actions/ci-status/post.sh against a stub `gh` (no network).
# The stub plays one scripted response per call from $T/responses/<n>.
# Run: test/ci-status-post.test.sh
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
sut="$here/../.github/actions/ci-status/post.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
mkdir -p "$T/bin"
cat > "$T/bin/gh" <<'STUB'
#!/usr/bin/env bash
n=$(( $(cat "$T/calls" 2>/dev/null || echo 0) + 1 )); echo "$n" > "$T/calls"
printf '%s\n' "$@" > "$T/args.$n"
r="$T/responses/$n"
[ -f "$r" ] || { echo "stub: no response $n" >&2; exit 1; }
cat "$r"; exit "$(cat "$r.rc" 2>/dev/null || echo 0)"
STUB
chmod +x "$T/bin/gh"
export PATH="$T/bin:$PATH" T GH_TOKEN=x CI_STATUS_BACKOFF="0 0 0"
export GITHUB_REPOSITORY=boonty-io/demo GITHUB_SERVER_URL=https://github.com GITHUB_RUN_ID=9
export CONTEXT=ci/checks JOB_STATUS=success DESCRIPTION=""
S=3333333333333333333333333333333333333333
ok='HTTP/2.0 201 Created
Content-Type: application/json

{"context":"ci/checks","state":"success","url":"https://api.github.com/repos/boonty-io/demo/statuses/3333333"}'
fail=0
# respond <n> <rc> <text>
respond() { mkdir -p "$T/responses"; printf '%s' "$3" > "$T/responses/$1"; echo "$2" > "$T/responses/$1.rc"; }
reset() { rm -rf "$T/responses" "$T/calls" "$T"/args.*; }
check() { if eval "$2"; then echo "✓ $1"; else echo "✗ $1"; fail=$((fail + 1)); fi; }
calls() { cat "$T/calls" 2>/dev/null || echo 0; }

reset; respond 1 1 ''; respond 2 0 "$ok"
out="$(GITHUB_SHA=$S GITHUB_EVENT_NAME=merge_group HEAD_SHA="" "$sut" 2>&1)"; rc=$?
check "retries an empty first response, then posts" '[ "$rc" = 0 ] && [ "$(calls)" = 2 ]'
check "posts to GITHUB_SHA on merge_group with no head-sha" 'grep -qx "repos/boonty-io/demo/statuses/$S" "$T/args.2"'
check "logs which sha it posts to" 'printf "%s" "$out" | grep -q "ci/checks success to 3333333 (merge_group)"'

reset; for i in 1 2 3 4; do respond $i 0 $'HTTP/2.0 502 Bad Gateway\n\n'; done
out="$(GITHUB_SHA=$S GITHUB_EVENT_NAME=merge_group HEAD_SHA="" "$sut" 2>&1)"; rc=$?
check "gives up after 4 tries and fails" '[ "$rc" != 0 ] && [ "$(calls)" = 4 ]'
check "fails with the HTTP status code" 'printf "%s" "$out" | grep -q "HTTP 502"'

reset; respond 1 1 $'HTTP/2.0 422 Unprocessable Entity\n\n{"message":"No commit found for SHA"}'
out="$(GITHUB_SHA=$S GITHUB_EVENT_NAME=push HEAD_SHA="" "$sut" 2>&1)"; rc=$?
check "does not retry a 4xx other than 429" '[ "$rc" != 0 ] && [ "$(calls)" = 1 ] && printf "%s" "$out" | grep -q "HTTP 422"'

reset; respond 1 1 $'HTTP/2.0 429 Too Many Requests\n\n'; respond 2 0 "$ok"
GITHUB_SHA=$S GITHUB_EVENT_NAME=push HEAD_SHA="" "$sut" > /dev/null 2>&1; rc=$?
check "retries a 429, then posts" '[ "$rc" = 0 ] && [ "$(calls)" = 2 ]'

reset; respond 1 0 $'warning: something on stderr\nHTTP/2.0 201 Created\n\n{"state":"success"}'
GITHUB_SHA=$S GITHUB_EVENT_NAME=push HEAD_SHA="" "$sut" > /dev/null 2>&1; rc=$?
check "reads the status line after a stderr line" '[ "$rc" = 0 ] && [ "$(calls)" = 1 ]'

reset; respond 1 0 "$ok"
H=4444444444444444444444444444444444444444
GITHUB_SHA=$S GITHUB_EVENT_NAME=workflow_dispatch HEAD_SHA=$H "$sut" > /dev/null 2>&1; rc=$?
check "a moved branch posts failure" '[ "$rc" = 0 ] && grep -qx "state=failure" "$T/args.1"'

[ "$fail" = 0 ] && echo "all passed" || { echo "$fail failed"; exit 1; }
