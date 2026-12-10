#!/usr/bin/env bash
# Tests for scripts/base-guard.sh and static checks on .github/workflows/base-guard.yml.
# Run: test/base-guard.test.sh
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
root="$here/.."
sut="$root/scripts/base-guard.sh"
wf="$root/.github/workflows/base-guard.yml"
S=0123456789abcdef0123456789abcdef01234567
fail=0; n=0
ok() { n=$((n + 1)); echo "✓ $1"; }
ko() { n=$((n + 1)); fail=$((fail + 1)); echo "✗ $1"; }

# A stub gh: answers `gh api repos/<repo>/pulls/<n> --jq ...` from $STUB_PR (head ref and
# head repo, tab-separated), fails when STUB_FAIL=1, and logs its argv.
stub="$(mktemp -d)"
trap 'rm -rf "$stub"' EXIT
cat >"$stub/gh" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$STUB_LOG"
[ "${STUB_FAIL:-0}" = 1 ] && { echo "HTTP 404" >&2; exit 1; }
printf '%s\n' "$STUB_PR"
EOF
chmod +x "$stub/gh"

# run <want rc> <label> VAR=value...: runs the script with only the given env (plus PATH),
# defaults for a same-repo pull_request into main with delivery branch staging.
run() {
  local want="$1" label="$2"; shift 2
  local out rc
  out="$(env -i PATH="$stub:$PATH" STUB_LOG="$stub/log" STUB_PR="${STUB_PR:-}" STUB_FAIL="${STUB_FAIL:-0}" \
    EVENT=pull_request REPO=boonty-io/api-core DELIVERY_BRANCH=staging \
    BASE_REF=main HEAD_REPO=boonty-io/api-core "$@" bash "$sut" 2>&1)"; rc=$?
  if [ "$rc" = "$want" ]; then ok "$label (rc=$rc)"; else ko "$label: want rc=$want, got rc=$rc: $out"; fi
  LAST="$out"
}

# --- pull_request -------------------------------------------------------------------
run 0 "staging into main" HEAD_REF=staging
run 0 "develop into main when develop is the delivery branch" HEAD_REF=develop DELIVERY_BRANCH=develop
run 1 "staging into main when develop is the delivery branch" HEAD_REF=staging DELIVERY_BRANCH=develop
run 0 "hotfix/x into main" HEAD_REF=hotfix/backport-2796-fast-uri
run 1 "hotfix/ alone into main" HEAD_REF=hotfix/
run 1 "a branch named hotfix into main" HEAD_REF=hotfix
run 1 "feat/x into main" HEAD_REF=feat/x
case "$LAST" in *"::error::"*staging*hotfix/*feat/x*) ok "the error names the head and what is allowed" ;; *) ko "error text: $LAST" ;; esac
run 1 "fix/hotfix-sentry into main (hotfix inside the name)" HEAD_REF=fix/hotfix-sentry-4xx-to-main
run 1 "a fork's staging into main" HEAD_REF=staging HEAD_REPO=someone/api-core
run 1 "a fork's hotfix into main" HEAD_REF=hotfix/x HEAD_REPO=someone/api-core
run 1 "an empty head repo" HEAD_REF=staging HEAD_REPO=
run 0 "feat/x into staging (not the protected branch)" HEAD_REF=feat/x BASE_REF=staging
case "$LAST" in *"::notice::"*) ok "a PR into another base gets a notice" ;; *) ko "no notice: $LAST" ;; esac
run 1 "a head with a disallowed character" HEAD_REF='feat/x$(id)'
run 1 "a head with a newline" HEAD_REF=$'staging\nhotfix/x'
run 1 "a head with a carriage return" HEAD_REF=$'staging\r'
run 0 "a head repo that differs only in case" HEAD_REF=staging HEAD_REPO=Boonty-IO/API-Core
run 1 "an empty head" HEAD_REF=
run 1 "an empty base" HEAD_REF=staging BASE_REF=
run 1 "an empty delivery branch" HEAD_REF=staging DELIVERY_BRANCH=
run 1 "an empty delivery branch, even for a hotfix" HEAD_REF=hotfix/x DELIVERY_BRANCH=
run 1 "an empty repo, even with an empty head repo" HEAD_REF=staging REPO= HEAD_REPO=
run 1 "a hotfix head with a newline" HEAD_REF=$'hotfix/x\n::notice::y'
run 1 "a hotfix head with a space" HEAD_REF='hotfix/x y'
run 1 "an unknown event" EVENT=push HEAD_REF=staging

# Dependabot lane: a dependabot/* head passes only when GitHub says dependabot[bot]
# opened the PR (a login cannot hold [ or ]); a branch merely named so is refused.
D=dependabot/npm_and_yarn/fast-uri-3.0.2
run 0 "Dependabot's own PR into main" HEAD_REF=$D PR_AUTHOR='dependabot[bot]'
case "$LAST" in *"::warning::"*staging*) ok "a Dependabot PR is reminded to reach staging too" ;; *) ko "no warning: $LAST" ;; esac
run 1 "a dependabot/* branch opened by a person (spoof)" HEAD_REF=$D PR_AUTHOR=amelie
case "$LAST" in *"::error::"*"$D"*) ok "the spoof's error names the head" ;; *) ko "spoof error text: $LAST" ;; esac
run 1 "a dependabot/* branch with no author" HEAD_REF=$D PR_AUTHOR=
run 1 "a dependabot/* branch with no author variable" HEAD_REF=$D
run 1 "author dependabot without [bot]" HEAD_REF=$D PR_AUTHOR=dependabot
run 1 "author Dependabot[bot] (case)" HEAD_REF=$D PR_AUTHOR='Dependabot[bot]'
run 1 "author dependabot[bot]x" HEAD_REF=$D PR_AUTHOR='dependabot[bot]x'
run 1 "dependabot/ alone" HEAD_REF=dependabot/ PR_AUTHOR='dependabot[bot]'
run 1 "a fork's dependabot/* even from dependabot[bot]" HEAD_REF=$D HEAD_REPO=someone/api-core PR_AUTHOR='dependabot[bot]'
run 1 "feat/x from dependabot[bot]" HEAD_REF=feat/x PR_AUTHOR='dependabot[bot]'

# --- merge_group --------------------------------------------------------------------
mg() { run "$@" EVENT=merge_group MG_HEAD_REF="refs/heads/gh-readonly-queue/main/pr-42-$S" MG_BASE_REF=refs/heads/main BASE_REF= HEAD_REF= HEAD_REPO=; }
: >"$stub/log"
STUB_PR=$'staging\nboonty-io/api-core\namelie' mg 0 "queue entry for a PR from staging"
if grep -qx 'api repos/boonty-io/api-core/pulls/42 --jq .head.ref, (.head.repo.full_name // ""), (.user.login // "")' "$stub/log"; then ok "reads PR 42 of this repo, with its author"; else ko "gh argv: $(cat "$stub/log")"; fi
STUB_PR=$'dependabot/npm_and_yarn/x\nboonty-io/api-core\ndependabot[bot]' mg 0 "queue entry for Dependabot's own PR"
STUB_PR=$'dependabot/npm_and_yarn/x\nboonty-io/api-core\namelie' mg 1 "queue entry for a dependabot/* branch a person opened"
STUB_PR=$'dependabot/npm_and_yarn/x\nboonty-io/api-core\n' mg 1 "queue entry for a dependabot/* branch with no author"
STUB_PR=$'dependabot/npm_and_yarn/x\nboonty-io/api-core\namelie' mg 1 "queue path ignores a PR_AUTHOR in the env" PR_AUTHOR='dependabot[bot]'
STUB_PR=$'dependabot/npm_and_yarn/x\n\ndependabot[bot]' mg 1 "queue entry whose head repo was deleted, from dependabot[bot]"
case "$LAST" in *"branch of 'unknown'"*) ok "a deleted head repo stays empty, not shifted" ;; *) ko "deleted head repo text: $LAST" ;; esac
STUB_PR=$'feat/x\nboonty-io/api-core\namelie' mg 1 "queue entry for a PR from feat/x"
STUB_PR=$'staging\nsomeone/api-core\namelie' mg 1 "queue entry for a fork's staging"
STUB_PR=$'staging\n\namelie' mg 1 "queue entry whose head repo was deleted (null)"
STUB_PR=$'staging\tboonty-io/api-core' STUB_FAIL=1 mg 1 "queue entry whose PR cannot be read"
case "$LAST" in *"could not read pull request #42"*) ok "says the PR could not be read" ;; *) ko "unreadable PR text: $LAST" ;; esac
STUB_PR=$'staging\tboonty-io/api-core' run 1 "a malformed queue ref" EVENT=merge_group MG_HEAD_REF=refs/heads/feat/x MG_BASE_REF=refs/heads/main
STUB_PR=$'feat/x\tboonty-io/api-core' run 0 "a queue entry on another base" EVENT=merge_group MG_HEAD_REF="refs/heads/gh-readonly-queue/staging/pr-42-$S" MG_BASE_REF=refs/heads/staging
STUB_FAIL=1 run 0 "a queue entry on another base never calls the API" EVENT=merge_group MG_HEAD_REF="refs/heads/gh-readonly-queue/staging/pr-42-$S" MG_BASE_REF=refs/heads/staging

# --- the workflow -------------------------------------------------------------------
if [ -f "$wf" ]; then
  grep -q 'pull_request_target' "$wf" && ko "workflow mentions pull_request_target" || ok "no pull_request_target"
  grep -qE '^  workflow_call:' "$wf" && ok "reusable (workflow_call)" || ko "not workflow_call"
  grep -qE '^    name: base-guard$' "$wf" && ok "job reports as base-guard" || ko "job name is not base-guard"
  if python3 - "$wf" <<'PY'
import re, sys
# every run: step, inline or block, must hold no ${{ }}
lines = open(sys.argv[1]).read().split("\n")
bad = False
for i, line in enumerate(lines):
    m = re.match(r"^( *)(?:- )?run:(.*)$", line)
    if not m:
        continue
    body = [m.group(2)]
    ind = len(m.group(1))
    for nxt in lines[i + 1:]:
        if nxt.strip() and len(nxt) - len(nxt.lstrip()) <= ind:
            break
        body.append(nxt)
    if "${{" in "\n".join(body):
        bad = True
sys.exit(1 if bad else 0)
PY
  then ok "no \${{ }} inside run:"; else ko "\${{ }} inside a run: block"; fi
  perms="$(awk '/^    permissions:/{p=1;next} p&&/^      [a-z-]+:/{print $1 $2} p&&!/^      /{p=0}' "$wf" | sort | tr '\n' ' ')"
  [ "$perms" = "contents:read pull-requests:read " ] && ok "job permissions: contents read, pull-requests read" || ko "job permissions: $perms"
  # a caller that omits runs_on (the template does) must still get a runner
  if python3 - "$wf" <<'PY'
import json, re, sys
m = re.search(r"\n      runs_on:\n(?:        .*\n)*?        default: '(.*)'\n", open(sys.argv[1]).read())
v = json.loads(m.group(1)) if m else None
sys.exit(0 if isinstance(v, (str, list)) and v else 1)
PY
  then ok "runs_on defaults to a runner label in JSON"; else ko "runs_on has no JSON default"; fi
  grep -q '^permissions: {}' "$wf" && ok "workflow-level permissions: {}" || ko "workflow-level permissions not empty"
  grep -qF 'PR_AUTHOR: ${{ github.event.pull_request.user.login }}' "$wf" && ok "passes the PR author from the event" || ko "PR_AUTHOR is not set from pull_request.user.login"
  for f in scripts/base-guard.sh scripts/merge-group-target.sh; do
    grep -qF "            $f" "$wf" && ok "sparse-checks out $f" || ko "does not check out $f"
  done
else
  ko "no workflow at $wf"
fi
grep -qF 'test/base-guard.test.sh' "$root/.github/workflows/ci.yml" && ok "ci runs this test" || ko "ci.yml does not run this test"
tpl="$root/templates/base-guard.yml"
if [ -f "$tpl" ]; then
  grep -qF 'types: [opened, edited, synchronize, reopened]' "$tpl" && ok "template: pull_request opened, edited, synchronize, reopened" || ko "template pull_request types"
  grep -qF 'types: [checks_requested]' "$tpl" && ok "template: merge_group" || ko "template has no merge_group"
  grep -q 'pull_request_target' "$tpl" && ko "template mentions pull_request_target" || ok "template: no pull_request_target"
  tperms="$(awk '/^    permissions:/{p=1;next} p&&/^      [a-z-]+:/{print $1 $2} p&&!/^      /{p=0}' "$tpl" | sort | tr '\n' ' ')"
  [ "$tperms" = "contents:read pull-requests:read " ] && ok "template grants contents read and pull-requests read" || ko "template permissions: $tperms"
else
  ko "no template at $tpl"
fi

echo "$((n - fail))/$n passed"
[ "$fail" = 0 ]
