#!/usr/bin/env python3
"""issue-link-check: does a pull request name its backlog issue?

    issue-link-check.py fetch   read the PR and its files, write them to $FACTS,
                                print bump_candidate=true|false to $GITHUB_OUTPUT
    issue-link-check.py judge   read $FACTS, apply the exemptions, read the named
                                issue(s), print the verdict

The rule is ai-config shared/60-backlog-issue-first.md: every PR body carries
`Issue: boonty-io/<repo>#<n>` (or a `Refs:`, `Closes:` or `Fixes:` line). The
parser and the verdict port ai-config scripts/issue-link.ts line for line,
plus one refusal of its own: a `.` or `..` repo segment is not a ref. The
exemptions are shared/60's (dependabot and renovate) and the gate runner's
(delivery, learnings, ai-config bump; scripts/gate.ts prExemption).

Environment: REPO (owner/name) and PR (number) name the pull request; FACTS
is the file between the two steps; ENFORCE=true makes a fail or an unknown
exit 1, otherwise it is a warning and the exit is 0; BUMP_ONLY=true|false is
the base classifier's answer for a bump candidate (scripts/ai-config-only.sh).
Reads go through `gh` (argv, never a shell), authenticated by GH_TOKEN.
Tested by test/issue-link-check.test.py.
"""
import json, os, re, subprocess, sys

FRAGMENT = "ai-config shared/60-backlog-issue-first.md"
HOUSEKEEPING_PREFIXES = ("shared-learnings/", "docs/projects/")
FILES_CAP = 3000  # the pulls/files API lists at most this many
DEPENDENCY_BOTS = {"dependabot[bot]", "renovate[bot]"}

_FLAGS = re.IGNORECASE | re.MULTILINE
KEYWORD = re.compile(r"^[ \t>*_-]*(?:issue|refs?|closes|fixes)[ \t]*:[ \t]*(.+)$", _FLAGS)
_REPO = r"boonty-io/(?!\.\.?(?:[#/]|$))[A-Za-z0-9._-]+"
REF = re.compile(
    rf"(?:https://github\.com/({_REPO})/issues/(\d{{1,10}})|\b({_REPO})#(\d{{1,10}})|(?<![\w/.-])#(\d{{1,10}}))\b",
    re.ASCII,
)
FENCE = re.compile(r"^(```|~~~)[\s\S]*?^\1", re.MULTILINE)
COMMENT = re.compile(r"<!--[\s\S]*?-->")

BUMP_TITLE = re.compile(r"^chore\(deps\): bump @boonty-io/ai-config to v(\d+\.\d+\.\d+)$", re.ASCII)
BUMP_BRANCH = re.compile(r"^chore/bump-ai-config-v(\d+\.\d+\.\d+)$", re.ASCII)
BUMP_STABLE_BRANCH = "chore/bump-ai-config-latest"
BUMP_BASES = {"staging", "develop", "main"}
LEARNINGS_TITLE = "docs(shared-learnings):"
LEARNINGS_PATH = re.compile(r"^shared-learnings/[^/]+\.md$")


def parse_claim(body):
    """('refs', [(repo or None, n), ...]) | ('pending',) | ('housekeeping',) | ('none',)"""
    text = COMMENT.sub("", FENCE.sub("", body))
    refs, pending, housekeeping = [], False, False
    for m in KEYWORD.finditer(text):
        rest = m.group(1).strip()
        if re.match(r"pending\b", rest, re.I | re.A):
            pending = True
        if re.match(r"none[ \t]*\([ \t]*housekeeping[ \t]*\)", rest, re.I):
            housekeeping = True
        for r in REF.finditer(rest):
            repo = r.group(1) or r.group(3)
            n = int(r.group(2) or r.group(4) or r.group(5))
            if n > 0:
                refs.append((repo, n))
    if refs:
        return ("refs", refs)
    if pending:
        return ("pending",)
    if housekeeping:
        return ("housekeeping",)
    return ("none",)


def evaluate(body, files, read, this_repo):
    """(status, reason, issue). read(repo, n) answers 'issue', 'pull_request',
    'absent' or 'error:<message>'; files is None when the list is incomplete."""
    cite = f"({FRAGMENT})"
    if body is None:
        return ("unknown", f"the PR body could not be read {cite}", None)
    claim = parse_claim(body)
    if claim[0] == "pending":
        return ("fail", f"Issue: pending — open the stub (`boonty-ai issue open --stub`) and name it {cite}", None)
    if claim[0] == "housekeeping":
        if files is None:
            return ("unknown", f"could not list every changed file for the housekeeping exemption {cite}", None)
        if files and all(f.startswith(HOUSEKEEPING_PREFIXES) for f in files):
            return ("exempt", f"housekeeping: the diff touches only {' or '.join(HOUSEKEEPING_PREFIXES)} {cite}", None)
        return ("fail", f"Issue: none (housekeeping) covers only a diff under {' or '.join(HOUSEKEEPING_PREFIXES)} {cite}", None)
    if claim[0] == "none":
        return ("fail", f"the PR body names no issue: add `Issue: boonty-io/<repo>#<n>` {cite}", None)
    unknown, bad = None, []
    for repo, n in claim[1]:
        full = repo or this_repo
        name = f"{full}#{n}"
        r = read(full, n)
        if r == "issue":
            return ("pass", f"names {name}", name)
        same = full.lower() == this_repo.lower()
        if r.startswith("error:") or (r == "absent" and not same):
            why = r[6:] if r.startswith("error:") else "not found with this repository's token, which reads no other private repository"
            unknown = unknown or ("unknown", f"{name} could not be read: {why} {cite}", None)
        else:
            bad.append(f"{name} {'was not found or is not readable' if r == 'absent' else 'is a pull request'}")
    return unknown or ("fail", f"no readable issue: {'; '.join(bad)} {cite}", None)


def is_bump_candidate(pr):
    """Title and branch of the dispatched ai-config bump PR. Not an exemption by
    itself: the content is pinned by the base's classifier (BUMP_ONLY)."""
    if pr["cross_repo"] or pr["base"] not in BUMP_BASES:
        return False
    t = BUMP_TITLE.match(pr["title"])
    if not t:
        return False
    if pr["head"] == BUMP_STABLE_BRANCH:
        return True
    b = BUMP_BRANCH.match(pr["head"])
    return bool(b) and b.group(1) == t.group(1)


def exemption(pr, files, bump_only):
    if pr["author"] in DEPENDENCY_BOTS and pr["author_type"] == "Bot":
        return "dependency-bot"
    # No other exemption applies to a fork: its branch and title are its author's.
    if pr["cross_repo"]:
        return None
    if pr["head"] in ("staging", "develop") and pr["base"] == "main":
        return "delivery"
    if (files and pr["title"].startswith(LEARNINGS_TITLE)
            and all(LEARNINGS_PATH.match(f) for f in files)):
        return "learnings"
    if bump_only is True and is_bump_candidate(pr):
        return "bump"
    return None


# ---- I/O ------------------------------------------------------------------

def gh(*args):
    return subprocess.run(["gh", *args], capture_output=True, text=True, timeout=60)


def say(enforce, msg):
    kind = "error" if enforce else "warning"
    # Workflow-command escaping: one annotation, whatever the API or the body says.
    msg = msg.replace("%", "%25").replace("\r", "%0D").replace("\n", "%0A")
    print(f"::{kind} title=issue-link-check::{msg}")


def summary(line):
    path = os.environ.get("GITHUB_STEP_SUMMARY")
    if path:
        with open(path, "a") as f:
            f.write(line + "\n")


def inputs():
    repo, pr = os.environ.get("REPO", ""), os.environ.get("PR", "")
    if not re.fullmatch(r"[A-Za-z0-9_.-]+/(?!\.\.?$)[A-Za-z0-9_.-]+", repo, re.A) or repo.split("/")[0] in (".", ".."):
        sys.exit(f"issue-link-check: '{repo}' is not an owner/repo")
    if not re.fullmatch(r"[1-9][0-9]{0,9}", pr, re.A):
        sys.exit(f"issue-link-check: '{pr}' is not a PR number")
    return repo, pr, os.environ.get("ENFORCE") == "true"


def fetch():
    repo, n, enforce = inputs()
    r = gh("api", f"repos/{repo}/pulls/{n}")
    if r.returncode != 0:
        say(enforce, f"could not read {repo}#{n}: {r.stderr.strip()[:200]}")
        return 1 if enforce else 0
    p = json.loads(r.stdout)
    pr = {
        "body": p.get("body"),
        "title": p.get("title") or "",
        "author": (p.get("user") or {}).get("login", ""),
        "author_type": (p.get("user") or {}).get("type", ""),
        "head": p["head"]["ref"],
        "base": p["base"]["ref"],
        "head_sha": p["head"]["sha"],
        "cross_repo": ((p["head"].get("repo") or {}).get("full_name") or "").lower() != repo.lower(),
    }
    files = None
    r = gh("api", "--paginate", "--slurp", f"repos/{repo}/pulls/{n}/files?per_page=100")
    if r.returncode == 0:
        entries = [e for page in json.loads(r.stdout) for e in page]
        if len(entries) < FILES_CAP:
            files = []
            for e in entries:
                files += [e["filename"]] + ([e["previous_filename"]] if e.get("previous_filename") else [])
    with open(os.environ["FACTS"], "w") as f:
        json.dump({"pr": pr, "files": files}, f)
    with open(os.environ["GITHUB_OUTPUT"], "a") as f:
        f.write(f"bump_candidate={'true' if is_bump_candidate(pr) else 'false'}\n")
        f.write(f"base_ref={pr['base']}\nhead_sha={pr['head_sha']}\n")
    return 0


def read_issue(repo, n):
    r = gh("api", f"repos/{repo}/issues/{n}")
    if r.returncode != 0:
        return "absent" if re.search(r"HTTP 40[4]|HTTP 410", r.stderr) else f"error:{r.stderr.strip()[:200]}"
    return "pull_request" if "pull_request" in json.loads(r.stdout) else "issue"


def judge():
    repo, n, enforce = inputs()
    try:
        facts = json.load(open(os.environ["FACTS"]))
    except (OSError, ValueError, KeyError):
        say(enforce, f"could not read {repo}#{n} (no facts from the fetch step) ({FRAGMENT})")
        return 1 if enforce else 0
    pr, files = facts["pr"], facts["files"]
    bump_only = {"true": True, "false": False}.get(os.environ.get("BUMP_ONLY", ""))
    ex = exemption(pr, files, bump_only)
    if ex:
        status, reason = "exempt", f"{ex} pull request"
    else:
        status, reason, _ = evaluate(pr["body"] or "", files, read_issue, repo)
        if status == "fail" and files is None and parse_claim(pr["body"] or "")[0] != "refs":
            reason += " (could not list every changed file, so no path exemption was tried)"
    line = f"#{n}: {status} — {reason}"
    summary(f"issue-link-check {line}")
    if status in ("pass", "exempt"):
        print(line)
        return 0
    say(enforce, line)
    return 1 if enforce else 0


if __name__ == "__main__":
    cmd = sys.argv[1] if len(sys.argv) > 1 else ""
    if cmd not in ("fetch", "judge"):
        sys.exit("usage: issue-link-check.py fetch|judge")
    sys.exit(fetch() if cmd == "fetch" else judge())
