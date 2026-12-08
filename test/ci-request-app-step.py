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
# Minted only when the caller passed the App; a caller without it keeps working.
assert "env.HAS_DISPATCH_APP == 'true'" in app["if"], app["if"]
assert wf["jobs"]["request"]["env"]["HAS_DISPATCH_APP"] == "${{ secrets.dispatch-app-private-key != '' }}"
secrets = wf[True]["workflow_call"]["secrets"]  # PyYAML reads the `on:` key as True
assert set(secrets) == {"dispatch-app-client-id", "dispatch-app-private-key"}, secrets
assert all(not v.get("required") for v in secrets.values()), secrets
# Reads and the PR comment keep the job token; only `gh workflow run` gets the App's.
assert dispatch["env"]["GH_TOKEN"] == "${{ github.token }}", dispatch["env"]
assert dispatch["env"]["DISPATCH_TOKEN"] == "${{ steps.app.outputs.token }}", dispatch["env"]
assert not [s for s in steps if "steps.app.outputs.token" in str(s) and s is not dispatch]
