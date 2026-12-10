#!/usr/bin/env bash
# Static checks on .github/workflows/pin-bump.yml: the consumer matrix is the
# list below (every repository that pins boonty-io/.github, with its PR base),
# the App key is read only in the main-only `pin-bump` environment, the token
# is scoped to one consumer, and the workflow has no PR-triggered entry point.
# Run: test/pin-bump-workflow.test.sh (needs python3 with PyYAML).
set -uo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.." || exit 1
wf=.github/workflows/pin-bump.yml
fail=0; n=0
ok() { n=$((n+1)); echo "✓ $1"; }
ko() { n=$((n+1)); fail=$((fail+1)); echo "✗ $1"; }

want='ai-config main
api-core staging
api-pos staging
api-webapp staging
boonty-admin staging
boonty-business staging
boonty-frontend staging
boonty-pos staging
boonty-spend main
crm main
docs staging
pos-android-e2e_autotests main
pos-app-android develop
webapp-admin staging
webapp-business staging
webapp-core staging'

got="$(python3 - "$wf" <<'PY'
import sys, yaml
w = yaml.safe_load(open(sys.argv[1]))
for e in sorted(w["jobs"]["bump"]["strategy"]["matrix"]["include"], key=lambda e: e["consumer"]):
    print(e["consumer"], e["base"])
PY
)" || { echo "✗ cannot parse $wf"; exit 1; }
if [ "$got" = "$want" ]; then ok "matrix is the 16 consumers with their bases"
else ko "matrix differs: $(diff <(echo "$want") <(echo "$got"))"; fi

python3 - "$wf" <<'PY' && ok "triggers, environment, token scope and concurrency" || ko "workflow shape (see above)"
import sys, yaml
w = yaml.safe_load(open(sys.argv[1]))
on = w.get(True, w.get("on"))
assert set(on) == {"schedule", "workflow_dispatch"}, f"triggers: {set(on)}"
assert w["permissions"] == {"contents": "read"}, w["permissions"]
assert w["concurrency"] == {"group": "pin-bump", "cancel-in-progress": False}, w["concurrency"]
job = w["jobs"]["bump"]
assert job["environment"] == "pin-bump", job.get("environment")
mint = [s for s in job["steps"] if "create-github-app-token" in s.get("uses", "")]
assert len(mint) == 1, "one mint step"
m = mint[0]["with"]
assert m["repositories"] == "${{ matrix.consumer }}", m["repositories"]
perms = {k for k in m if k.startswith("permission-")}
assert perms == {"permission-contents", "permission-pull-requests", "permission-workflows"}, perms
assert all(m[k] == "write" for k in perms)
PY

envs=rulesets/environments/.github.json
if jq -e '.[] | select(.name == "pin-bump") | .deployment_branch_policy.custom_branch_policies and .branch_policies == [{"name":"main","type":"branch"}]' "$envs" >/dev/null; then
  ok "pin-bump environment is restricted to main"; else ko "pin-bump environment missing or not main-only in $envs"; fi

if grep -q 'scripts/pin-bump.sh' "$wf" && grep -q 'scripts/pin-bump-plan.sh' "$wf"; then ok "the workflow calls both scripts"
else ko "the workflow does not call scripts/pin-bump.sh and scripts/pin-bump-plan.sh"; fi
if grep -q -- '--force-with-lease="refs/heads/${BRANCH_NAME}:${REMOTE_SHA}"' "$wf"; then ok "push is leased to the sha the facts were read at"
else ko "push is not leased"; fi

# The PR body's bot-review line: "answer the review" for an indexed consumer,
# the not-indexed reason for any other. The case statement is taken from the workflow itself.
snippet="$(awk '/case " \$\{GRAPHIFY_INDEXED\} " in/,/^ *esac$/' "$wf")"
indexed="$(sed -nE "s/^ *GRAPHIFY_INDEXED: '([^']*)'$/\1/p" "$wf")"
bot() { GRAPHIFY_INDEXED="$indexed" CONSUMER="$1" bash -c "$snippet"$'\n''printf %s "$BOT_REVIEW"'; }
if [ -n "$snippet" ] && [ "$(bot api-core)" = "No Graphify review: api-core is not indexed in the Graphify workspace." ]; then
  ok "a consumer outside the Graphify workspace gets the not-indexed line"; else ko "not-indexed line: '$(bot api-core)'"; fi
if [ "$(bot ai-config)" = "A Graphify review is expected on this repository: answer it before merge." ] \
   && [ "$(bot pos-app-android)" = "$(bot ai-config)" ]; then ok "an indexed consumer is told to answer the review"
else ko "indexed line: '$(bot ai-config)' / '$(bot pos-app-android)'"; fi
if [ "$(bot app-android)" = "$(bot api-core | sed 's/api-core/app-android/')" ] && [ "$(bot ai-config-x)" != "$(bot ai-config)" ]; then
  ok "a name that is only part of, or longer than, an indexed one is not indexed"; else ko "partial-name match: '$(bot app-android)'"; fi
if grep -q '^          ## Bot review$' "$wf" && grep -q '^          \${BOT_REVIEW}$' "$wf"; then ok "the body carries the Bot review section"
else ko "Bot review section missing from the body"; fi

# A current consumer: the plan sees `current`, and its `close` arm closes the
# overtaken PR only outside a dry run.
if grep -q -- '--argjson c "$CURRENT"' "$wf" && grep -q 'current: $c}' "$wf"; then ok "the plan's facts carry current"
else ko "the plan's facts do not carry current"; fi
arm="$(awk '/^            close\)$/{f=1} f{print} f&&/exit 0 ;;$/&&/outcome=closed/{exit}' "$wf")"
dry="$(grep -n 'DRY_RUN" = true' <<<"$arm" | head -1 | cut -d: -f1)"
shut="$(grep -n 'state=closed' <<<"$arm" | head -1 | cut -d: -f1)"
if [ -n "$dry" ] && [ -n "$shut" ] && [ "$dry" -lt "$shut" ] && grep -q 'exit 0' <<<"$(sed -n "${dry},$((shut-1))p" <<<"$arm")"; then
  ok "the close arm returns before closing in a dry run"; else ko "close arm: dry-run guard missing or after the close"; fi
if [ "$(grep -c 'state=closed' "$wf")" = 1 ]; then ok "only the close arm closes a PR"; else ko "state=closed appears $(grep -c 'state=closed' "$wf") times"; fi

echo "$((n-fail))/$n passed"
[ "$fail" = 0 ]
