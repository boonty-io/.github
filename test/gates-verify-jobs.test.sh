#!/usr/bin/env bash
# Which jobs of .github/workflows/gates-verify.yml run, per event type and bump
# kind: the job-level `if:` read out of the workflow and evaluated here.
#
#   target  merge_group only: a PR event names its PR itself.
#   bump    every merge_group entry (the event carries no title), and a PR
#           event whose title names an ai-config or pin bump. The title test is
#           looser than scripts/gates-verify.sh (exempt_bump, exempt_pin_bump)
#           on purpose: a title those rules accept must never skip the job,
#           or the daily bump PRs lose their exemption and fail closed.
#   verify  on every event, whatever target and bump did, so gates/verified
#           is posted for every open PR and every queue entry.
#
# The evaluator covers only what these `if:`s use: github.* paths, quoted
# strings, ==, &&, ||, !, contains() (case-insensitive, as on GitHub) and
# !cancelled() (true: nothing is cancelled here), and the implicit success()
# GitHub adds to an `if:` without a status function (false when a needed job
# was skipped).
# Run: test/gates-verify-jobs.test.sh   (needs python3 with PyYAML)
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
python3 - "$here/../.github/workflows/gates-verify.yml" "$here/../scripts/gates-verify.sh" <<'PY'
import re, sys, yaml

wf = yaml.safe_load(open(sys.argv[1]))
rules = open(sys.argv[2]).read()
jobs = wf["jobs"]

def lookup(ctx, path):
    cur = ctx
    for part in path.split("."):
        cur = cur.get(part) if isinstance(cur, dict) else None
    return cur

def runs(job, ctx):
    # As on GitHub: an `if:` with no status function (or no `if:`) carries an
    # implicit success(), so the job is skipped when a job it needs did not run.
    e = str(jobs[job].get("if", "success()")).strip()
    if e.startswith("${{"):
        e = e[3:-2]
    needs = jobs[job].get("needs", [])
    needs = [needs] if isinstance(needs, str) else needs
    if not re.search(r"\b(success|failure|always|cancelled)\(\)", e):
        e = "success() && (%s)" % e
    e = e.replace("!cancelled()", "True").replace("always()", "True").replace("failure()", "False")
    e = e.replace("success()", str(all(runs(n, ctx) for n in needs)))
    e = re.sub(r"\bgithub(?:\.[A-Za-z_]+)+", lambda m: "_l(%r)" % m.group(0), e)
    e = e.replace("&&", " and ").replace("||", " or ")
    e = re.sub(r"!(?!=)", " not ", e)
    # eval of this repo's own workflow text, the file under test, with no
    # builtins: nothing here reads untrusted input.
    env = {"__builtins__": {}, "_l": lambda p: lookup(ctx, p),
           "contains": lambda a, b: str(b).lower() in str(a or "").lower()}
    return bool(eval(e, env))

# The titles the verify-side rules accept, built from their own regexes.
ai_re = re.search(r'def bump_version:\s*\(\.title \| capture\("(.*?)"\)', rules).group(1)
pin_re = re.search(r'def pin_bump_sha:\s*\(\.title \| capture\("(.*?)"\)', rules).group(1)
def jq_to_py(r):
    return r.replace("\\\\", "\\").replace(r"\A", "^").replace(r"\z", "$")
titles = {
    "ai-config": "chore(deps): bump @boonty-io/ai-config to v0.164.2",
    "pin": "chore(ci): bump boonty-io/.github to " + "ab" * 20,
    "none": "feat(pos): add a till",
}
assert re.match(jq_to_py(ai_re).replace("(?<v>", "(?P<v>"), titles["ai-config"]), "ai-config title no longer matches bump_version"
assert re.match(jq_to_py(pin_re).replace("(?<s>", "(?P<s>"), titles["pin"]), "pin title no longer matches pin_bump_sha"

def ctx(event, title):
    if event == "pull_request_target":
        return {"github": {"event_name": event, "event": {"pull_request": {"number": 7, "title": title}}}}
    if event == "issue_comment":
        return {"github": {"event_name": event, "event": {"issue": {"number": 7, "title": title, "pull_request": {}}}}}
    return {"github": {"event_name": event, "event": {"merge_group": {"head_ref": "refs/heads/gh-readonly-queue/main/pr-7-x"}}}}

fail = 0
def check(label, got, want):
    global fail
    if got == want:
        print("✓ " + label)
    else:
        print("✗ %s: want %s, got %s" % (label, want, got)); fail += 1

for event in ("pull_request_target", "issue_comment", "merge_group"):
    for kind, title in titles.items():
        c = ctx(event, title)
        queue = event == "merge_group"
        check("%s / %s: target %s" % (event, kind, "runs" if queue else "skipped"), runs("target", c), queue)
        want_bump = queue or kind != "none"
        check("%s / %s: bump %s" % (event, kind, "runs" if want_bump else "skipped"), runs("bump", c), want_bump)
        check("%s / %s: verify runs" % (event, kind), runs("verify", c), True)

# The title test is case-insensitive and position-free: it must stay a
# superset of the exact rules, never a copy of them that can drift stricter.
for t in ("CHORE(deps): Bump @boonty-io/ai-config to v1.2.3", "x chore(ci): bump boonty-io/.github to y"):
    check("bump runs on the near-miss title %r (verify refuses it itself)" % t,
          runs("bump", ctx("pull_request_target", t)), True)

# verify still waits for both, so it reads their outputs, and the permission
# split holds: only verify may post a status.
check("verify needs target and bump", sorted(jobs["verify"].get("needs", [])), ["bump", "target"])
check("only verify holds statuses: write",
      [j for j, d in jobs.items() if (d.get("permissions") or {}).get("statuses") == "write"], ["verify"])
sys.exit(1 if fail else 0)
PY
