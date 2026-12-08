# Checks the shape of ci-request.yml's App-token step (boonty-io/.github#74).
# Run by test/ci-request-dispatch.test.sh: python3 test/ci-request-app-step.py <ci-request.yml>
import sys

import yaml

wf = yaml.safe_load(open(sys.argv[1]))
steps = wf["jobs"]["request"]["steps"]
app = next(s for s in steps if s.get("id") == "app")
dispatch = next(s for s in steps if s.get("name") == "Dispatch the suites")
w = app["with"]

# The token can dispatch workflows in the calling repository and nothing else.
assert w.get("permission-actions") == "write", w
assert [k for k in w if k.startswith("permission-")] == ["permission-actions"], w
assert w.get("owner") == "${{ github.repository_owner }}", w
assert w.get("repositories") == "${{ github.event.repository.name }}", w
# Minted only for a request that dispatches, and only when the caller passed the App;
# a caller without it keeps working.
for cond in ("steps.decide.outputs.go == 'true'", "steps.ready.outputs.skip != 'true'", "env.HAS_DISPATCH_APP == 'true'"):
    assert cond in app["if"], app["if"]
# Before the label is consumed, so a bad key fails the job with the label still on;
# and before the dispatch, which reads its output.
names = [s.get("name") for s in steps]
assert names.index(app["name"]) < names.index("Consume the label") < names.index("Dispatch the suites"), names
# Either secret turns the App on, so half a configuration fails at minting instead of
# silently keeping GITHUB_TOKEN.
assert wf["jobs"]["request"]["env"]["HAS_DISPATCH_APP"] == "${{ secrets.dispatch-app-client-id != '' || secrets.dispatch-app-private-key != '' }}"
secrets = wf[True]["workflow_call"]["secrets"]  # PyYAML reads the `on:` key as True
assert set(secrets) == {"dispatch-app-client-id", "dispatch-app-private-key"}, secrets
assert all(not v.get("required") for v in secrets.values()), secrets
# Reads and the PR comment keep the job token; only `gh workflow run` gets the App's.
assert dispatch["env"]["GH_TOKEN"] == "${{ github.token }}", dispatch["env"]
assert dispatch["env"]["DISPATCH_TOKEN"] == "${{ steps.app.outputs.token }}", dispatch["env"]
assert not [s for s in steps if "steps.app.outputs.token" in str(s) and s is not dispatch]
