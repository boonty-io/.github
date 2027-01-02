#!/usr/bin/env bash
# The PR-glue jobs run on `ubuntu-slim` (1 vCPU, a container, no Docker, a
# 15-minute job cap: docs.github.com/en/actions/reference/runners/github-hosted-runners),
# and every job that runs there fits it.
#
# A job's runner is its `runs-on`, or, for `${{ fromJSON(inputs.runs_on) }}`,
# the default of its workflow's `runs_on` input (a caller may still pass its own).
# Run: test/slim-runner-jobs.test.sh   (needs python3 with PyYAML)
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
python3 - "$here/../.github/workflows" <<'PY'
import glob, json, os, sys, yaml

# workflow file -> jobs expected on ubuntu-slim.
slim = {
    "base-guard.yml": ["guard"],
    "bot-review-check.yml": ["check"],
    "ci-hint.yml": ["hint"],
    "ci-request.yml": ["request"],
    "claude-security-scan.yml": ["file-issue"],
    "coauthor-check.yml": ["scan"],
    "gates-verify.yml": ["target", "verify"],
    "issue-link-check.yml": ["check"],
    "pr-status.yml": ["label"],
}
fail = 0
def check(label, ok, why=""):
    global fail
    print(("✓ " if ok else "✗ ") + label + ("" if ok else ": " + why))
    fail += 0 if ok else 1

def runner(wf, job):
    r = job.get("runs-on")
    if isinstance(r, str) and "inputs.runs_on" in r:
        inputs = ((wf.get(True) or wf.get("on") or {}).get("workflow_call") or {}).get("inputs") or {}
        return json.loads(inputs["runs_on"]["default"])
    return r

seen = set()
for path in sorted(glob.glob(os.path.join(sys.argv[1], "*.yml"))):
    name = os.path.basename(path)
    wf = yaml.safe_load(open(path))
    for jid, job in (wf.get("jobs") or {}).items():
        seen.add((name, jid))
        if "uses" in job:
            continue
        r = runner(wf, job)
        on_slim = r == "ubuntu-slim"
        want = jid in slim.get(name, [])
        check("%s / %s on %s" % (name, jid, r), on_slim == want,
              "expected " + ("ubuntu-slim" if want else "not ubuntu-slim"))
        if on_slim:
            t = job.get("timeout-minutes")
            check("%s / %s fits the 15-minute cap" % (name, jid), isinstance(t, int) and t <= 15,
                  "timeout-minutes is %r" % t)
            check("%s / %s needs no container or service" % (name, jid),
                  "container" not in job and "services" not in job, "uses container/services")
            steps = job.get("steps", [])
            runs = " ".join(str(s.get("run", "")) for s in steps)
            check("%s / %s runs no docker" % (name, jid),
                  "docker " not in runs and not any(str(s.get("uses", "")).startswith("docker://") for s in steps),
                  "a step runs docker or uses a docker:// action")
# A listed job that was renamed or removed must not pass by going unseen.
for name, ids in slim.items():
    for jid in ids:
        check("%s / %s exists" % (name, jid), (name, jid) in seen, "no such job")
sys.exit(1 if fail else 0)
PY
