#!/usr/bin/env python3
"""Cases for scripts/issue-link-check.py. Run: python3 test/issue-link-check.test.py

Pure cases import the module (parser, verdict, exemptions). CLI cases run it
with a stub `gh` first on PATH that answers from files in a control directory,
so every read the script makes is one this file wrote.
"""
import importlib.util, json, os, stat, subprocess, sys, tempfile, unittest

HERE = os.path.dirname(os.path.abspath(__file__))
SCRIPT = os.path.join(HERE, "..", "scripts", "issue-link-check.py")
spec = importlib.util.spec_from_file_location("ilc", SCRIPT)
ilc = importlib.util.module_from_spec(spec)
spec.loader.exec_module(ilc)

REPO = "boonty-io/api-pos"


def rd(path):
    with open(path) as f:
        return f.read()


def reader(answers):
    """read(repo, n) from a dict keyed 'repo#n'; missing keys are 'absent'."""
    return lambda repo, n: answers.get(f"{repo}#{n}", "absent")


class Parse(unittest.TestCase):
    def refs(self, body):
        c = ilc.parse_claim(body)
        self.assertEqual(c[0], "refs", c)
        return c[1]

    def test_each_keyword_with_a_colon(self):
        for kw in ("Issue", "issue", "Refs", "Ref", "Closes", "Fixes"):
            self.assertEqual(self.refs(f"{kw}: boonty-io/api-pos#12"), [("boonty-io/api-pos", 12)], kw)

    def test_no_colon_is_no_claim(self):
        self.assertEqual(ilc.parse_claim("Fixes the flaky test, see boonty-io/api-pos#5"), ("none",))

    def test_list_and_quote_prefixes(self):
        self.assertEqual(self.refs("- Issue: #7"), [(None, 7)])
        self.assertEqual(self.refs("> **Issue**: #7".replace("**Issue**", "Issue")), [(None, 7)])

    def test_three_ref_shapes(self):
        self.assertEqual(
            self.refs("Issue: https://github.com/boonty-io/ai-config/issues/1830 boonty-io/.github#84 #3"),
            [("boonty-io/ai-config", 1830), ("boonty-io/.github", 84), (None, 3)],
        )

    def test_dot_segments_are_not_refs(self):
        self.assertEqual(ilc.parse_claim("Issue: boonty-io/..#1"), ("none",))
        self.assertEqual(ilc.parse_claim("Issue: boonty-io/.#1"), ("none",))
        self.assertEqual(ilc.parse_claim("Issue: https://github.com/boonty-io/../issues/1"), ("none",))

    def test_other_owner_is_not_a_ref(self):
        self.assertEqual(ilc.parse_claim("Issue: evil/api-pos#1"), ("none",))

    def test_fences_and_comments_are_ignored(self):
        for body in ("```\nIssue: #4\n```", "~~~\nIssue: #4\n~~~", "<!-- Issue: #4 -->", "<!--\nIssue: #4\n-->"):
            self.assertEqual(ilc.parse_claim(body), ("none",), body)

    def test_pending_and_housekeeping(self):
        self.assertEqual(ilc.parse_claim("Issue: pending"), ("pending",))
        self.assertEqual(ilc.parse_claim("Issue: none (housekeeping)"), ("housekeeping",))
        self.assertEqual(self.refs("Issue: pending\nRefs: #9"), [(None, 9)])

    def test_zero_is_not_a_ref(self):
        self.assertEqual(ilc.parse_claim("Issue: #0"), ("none",))

    def test_crlf_body(self):
        self.assertEqual(self.refs("Summary\r\nIssue: #12\r\nmore"), [(None, 12)])
        self.assertEqual(ilc.parse_claim("Issue: pending\r\n"), ("pending",))
        self.assertEqual(ilc.parse_claim("```\r\nIssue: #4\r\n```\r\n"), ("none",))

    def test_non_ascii_digits_are_not_refs(self):
        self.assertEqual(ilc.parse_claim("Issue: #\u0663"), ("none",))

    def test_ref_digits_are_capped(self):
        self.assertEqual(ilc.parse_claim("Issue: #12345678901"), ("none",))
        self.assertEqual(self.refs("Issue: #1234567890"), [(None, 1234567890)])


class Evaluate(unittest.TestCase):
    def ev(self, body, answers=None, files=("src/a.ts",)):
        return ilc.evaluate(body, list(files), reader(answers or {}), REPO)

    def test_issue_passes(self):
        s, _, issue = self.ev("Issue: #12", {f"{REPO}#12": "issue"})
        self.assertEqual((s, issue), ("pass", f"{REPO}#12"))

    def test_same_repo_by_full_name(self):
        self.assertEqual(self.ev("Issue: boonty-io/api-pos#12", {f"{REPO}#12": "issue"})[0], "pass")
        # repo names compare case-insensitively: same repo, so a 404 is a fail
        self.assertEqual(self.ev("Issue: boonty-io/API-POS#12")[0], "fail")

    def test_pull_request_fails(self):
        s, reason, _ = self.ev("Issue: #12", {f"{REPO}#12": "pull_request"})
        self.assertEqual(s, "fail")
        self.assertIn("is a pull request", reason)

    def test_same_repo_absent_fails(self):
        self.assertEqual(self.ev("Issue: #12")[0], "fail")

    def test_cross_repo_absent_is_unknown(self):
        s, reason, _ = self.ev("Issue: boonty-io/ai-config#1830")
        self.assertEqual(s, "unknown")
        self.assertIn("token", reason)

    def test_error_is_unknown(self):
        self.assertEqual(self.ev("Issue: #12", {f"{REPO}#12": "error:HTTP 502"})[0], "unknown")

    def test_later_good_ref_passes(self):
        self.assertEqual(self.ev("Issue: #1 #2", {f"{REPO}#2": "issue"})[0], "pass")

    def test_none_and_pending_fail(self):
        self.assertEqual(self.ev("no claim here")[0], "fail")
        s, reason, _ = self.ev("Issue: pending")
        self.assertEqual(s, "fail")
        self.assertIn("--stub", reason)

    def test_housekeeping(self):
        hk = "Issue: none (housekeeping)"
        self.assertEqual(self.ev(hk, files=["shared-learnings/x.md", "docs/projects/a/b.md"])[0], "exempt")
        self.assertEqual(self.ev(hk, files=["shared-learnings/x.md", "src/a.ts"])[0], "fail")
        self.assertEqual(self.ev(hk, files=[])[0], "fail")
        self.assertEqual(ilc.evaluate(hk, None, reader({}), REPO)[0], "unknown")

    def test_null_body_is_unknown(self):
        self.assertEqual(ilc.evaluate(None, [], reader({}), REPO)[0], "unknown")


def pr(**kw):
    base = dict(author="amelie", author_type="User", title="feat: x", head="feat/x", base="staging", cross_repo=False)
    base.update(kw)
    return base


BUMP = dict(title="chore(deps): bump @boonty-io/ai-config to v0.70.1", head="chore/bump-ai-config-latest", base="staging")


class Exemption(unittest.TestCase):
    def ex(self, p, files=("src/a.ts",), bump_only=None):
        return ilc.exemption(p, list(files), bump_only)

    def test_dependency_bots(self):
        self.assertEqual(self.ex(pr(author="dependabot[bot]", author_type="Bot")), "dependency-bot")
        self.assertEqual(self.ex(pr(author="renovate[bot]", author_type="Bot")), "dependency-bot")

    def test_agent_bots_and_lookalikes_are_not_exempt(self):
        self.assertIsNone(self.ex(pr(author="claude[bot]", author_type="Bot")))
        self.assertIsNone(self.ex(pr(author="github-actions[bot]", author_type="Bot")))
        self.assertIsNone(self.ex(pr(author="dependabot[bot]", author_type="User")))

    def test_delivery(self):
        self.assertEqual(self.ex(pr(head="staging", base="main")), "delivery")
        self.assertEqual(self.ex(pr(head="develop", base="main")), "delivery")
        self.assertIsNone(self.ex(pr(head="staging", base="main", cross_repo=True)))
        self.assertIsNone(self.ex(pr(head="staging", base="develop")))

    def test_learnings(self):
        t = "docs(shared-learnings): x"
        self.assertEqual(self.ex(pr(title=t), files=["shared-learnings/a.md"]), "learnings")
        self.assertIsNone(self.ex(pr(title=t), files=["shared-learnings/a/b.md"]))
        self.assertIsNone(self.ex(pr(title=t), files=["shared-learnings/a.md", "x.md"]))
        self.assertIsNone(self.ex(pr(title="docs: x"), files=["shared-learnings/a.md"]))
        self.assertIsNone(self.ex(pr(title=t, cross_repo=True), files=["shared-learnings/a.md"]))
        self.assertIsNone(ilc.exemption(pr(title=t), None, None))

    def test_bump_candidate(self):
        self.assertTrue(ilc.is_bump_candidate(pr(**BUMP)))
        self.assertTrue(ilc.is_bump_candidate(pr(**{**BUMP, "head": "chore/bump-ai-config-v0.70.1"})))
        self.assertFalse(ilc.is_bump_candidate(pr(**{**BUMP, "head": "feat/sneaky"})))
        self.assertFalse(ilc.is_bump_candidate(pr(**{**BUMP, "head": "chore/bump-ai-config-v0.69.0"})))
        self.assertFalse(ilc.is_bump_candidate(pr(**{**BUMP, "base": "release"})))
        self.assertFalse(ilc.is_bump_candidate(pr(**{**BUMP, "title": "chore(deps): bump lodash"})))
        self.assertFalse(ilc.is_bump_candidate(pr(**BUMP, cross_repo=True)))

    def test_bump_needs_the_classifier(self):
        self.assertEqual(self.ex(pr(**BUMP), bump_only=True), "bump")
        self.assertIsNone(self.ex(pr(**BUMP), bump_only=False))
        self.assertIsNone(self.ex(pr(**BUMP), bump_only=None))
        self.assertIsNone(self.ex(pr(title="feat: x"), bump_only=True))


GH_STUB = r'''#!/usr/bin/env python3
import os, sys
ctl = os.environ["STUB_CTL"]
args = sys.argv[1:]
with open(os.path.join(ctl, "calls"), "a") as f:
    f.write(" ".join(args) + "\n")
path = next((a for a in args if a.startswith("repos/")), "")
key = path.replace("/", "_").replace("?", "_")
for ext, rc in ((".json", 0), (".404", 1), (".err", 1)):
    p = os.path.join(ctl, key + ext)
    if os.path.exists(p):
        out = open(p).read()
        if rc:
            sys.stderr.write(out)
        else:
            sys.stdout.write(out)
        sys.exit(rc)
sys.stderr.write("stub gh: no answer for " + path + "\n")
sys.exit(99)
'''


class Cli(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.ctl = os.path.join(self.tmp.name, "ctl")
        self.bin = os.path.join(self.tmp.name, "bin")
        os.makedirs(self.ctl)
        os.makedirs(self.bin)
        gh = os.path.join(self.bin, "gh")
        with open(gh, "w") as f:
            f.write(GH_STUB)
        os.chmod(gh, os.stat(gh).st_mode | stat.S_IEXEC)
        self.facts = os.path.join(self.tmp.name, "facts.json")
        self.out = os.path.join(self.tmp.name, "out")

    def tearDown(self):
        self.tmp.cleanup()

    def answer(self, path, payload, kind="json"):
        with open(os.path.join(self.ctl, path.replace("/", "_").replace("?", "_") + "." + kind), "w") as f:
            f.write(payload if isinstance(payload, str) else json.dumps(payload))

    def pr_answer(self, body="Issue: #12", **kw):
        p = {"body": body, "title": kw.get("title", "feat: x"),
             "user": {"login": kw.get("author", "amelie"), "type": kw.get("author_type", "User")},
             "head": {"ref": kw.get("head", "feat/x"), "sha": "a" * 40, "repo": {"full_name": kw.get("head_repo", REPO)}},
             "base": {"ref": kw.get("base", "staging"), "repo": {"full_name": REPO}}}
        self.answer(f"repos/{REPO}/pulls/7", p)
        # --paginate --slurp: one array per page
        self.answer(f"repos/{REPO}/pulls/7/files?per_page=100", [[{"filename": f} for f in kw.get("files", ["src/a.ts"])]])

    def run_cli(self, *args, **env):
        e = dict(os.environ, PATH=self.bin + os.pathsep + os.environ["PATH"], STUB_CTL=self.ctl,
                 REPO=REPO, PR="7", FACTS=self.facts, GITHUB_OUTPUT=self.out)
        e.pop("GITHUB_STEP_SUMMARY", None)
        e.update(env)
        return subprocess.run([sys.executable, SCRIPT, *args], env=e, capture_output=True, text=True)

    def fetch_judge(self, **env):
        f = self.run_cli("fetch")
        self.assertEqual(f.returncode, 0, f.stdout + f.stderr)
        return self.run_cli("judge", **env)

    def test_fetch_writes_facts_and_candidate(self):
        self.pr_answer(**BUMP)
        r = self.run_cli("fetch")
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertIn("bump_candidate=true", rd(self.out))
        facts = json.loads(rd(self.facts))
        self.assertEqual((facts["pr"]["head"], facts["files"]), ("chore/bump-ai-config-latest", ["src/a.ts"]))
        self.assertIn("--paginate", rd(os.path.join(self.ctl, "calls")))

    def test_files_across_pages(self):
        self.pr_answer()
        self.answer(f"repos/{REPO}/pulls/7/files?per_page=100", [[{"filename": "a"}], [{"filename": "b"}]])
        self.assertEqual(self.run_cli("fetch").returncode, 0)
        self.assertEqual(json.loads(rd(self.facts))["files"], ["a", "b"])

    def test_renames_list_both_paths(self):
        self.pr_answer()
        self.answer(f"repos/{REPO}/pulls/7/files?per_page=100",
                    [[{"filename": "shared-learnings/a.md", "previous_filename": "src/a.ts", "status": "renamed"}]])
        self.assertEqual(self.run_cli("fetch").returncode, 0)
        self.assertEqual(json.loads(rd(self.facts))["files"], ["shared-learnings/a.md", "src/a.ts"])

    def test_capped_file_list_is_unknown(self):
        self.pr_answer(body="Issue: none (housekeeping)")
        self.answer(f"repos/{REPO}/pulls/7/files?per_page=100",
                    [[{"filename": f"shared-learnings/{i}.md"} for i in range(100)] for _ in range(30)])
        r = self.fetch_judge()
        self.assertIsNone(json.loads(rd(self.facts))["files"])
        self.assertIn("could not list", r.stdout)

    def test_pass(self):
        self.pr_answer()
        self.answer(f"repos/{REPO}/issues/12", {"number": 12})
        r = self.fetch_judge()
        self.assertEqual(r.returncode, 0, r.stdout)
        self.assertIn("pass", r.stdout)
        self.assertNotIn("::warning", r.stdout)

    def test_warn_only_fail_exits_zero_with_a_warning(self):
        self.pr_answer(body="no issue")
        r = self.fetch_judge()
        self.assertEqual(r.returncode, 0, r.stdout)
        self.assertIn("::warning title=issue-link-check::", r.stdout)

    def test_enforce_fail_exits_one(self):
        self.pr_answer(body="no issue")
        r = self.fetch_judge(ENFORCE="true")
        self.assertEqual(r.returncode, 1, r.stdout)
        self.assertIn("::error title=issue-link-check::", r.stdout)

    def test_enforce_unknown_exits_one(self):
        self.pr_answer()
        self.answer(f"repos/{REPO}/issues/12", "HTTP 502", kind="err")
        r = self.fetch_judge(ENFORCE="true")
        self.assertEqual(r.returncode, 1, r.stdout)
        self.assertIn("could not be read", r.stdout)

    def test_issue_404_and_pr(self):
        self.pr_answer()
        self.answer(f"repos/{REPO}/issues/12", "gh: Not Found (HTTP 404)", kind="404")
        self.assertIn("was not found", self.fetch_judge().stdout)
        self.answer(f"repos/{REPO}/issues/12", {"number": 12, "pull_request": {}})
        os.remove(os.path.join(self.ctl, f"repos/{REPO}/issues/12".replace("/", "_") + ".404"))
        self.assertIn("is a pull request", self.fetch_judge().stdout)

    def test_bump_exempt_only_with_the_classifier(self):
        self.pr_answer(body="", **BUMP)
        self.assertIn("exempt", self.fetch_judge(BUMP_ONLY="true").stdout)
        r = self.fetch_judge(BUMP_ONLY="false")
        self.assertIn("::warning", r.stdout)

    def test_dependabot_exempt_without_reading_issues(self):
        self.pr_answer(body="", author="dependabot[bot]", author_type="Bot")
        r = self.fetch_judge(ENFORCE="true")
        self.assertEqual(r.returncode, 0, r.stdout)
        self.assertIn("exempt", r.stdout)

    def test_pr_read_failure(self):
        self.answer(f"repos/{REPO}/pulls/7", "HTTP 500", kind="err")
        r = self.run_cli("fetch", ENFORCE="true")
        self.assertEqual(r.returncode, 1, r.stdout)
        self.assertIn("could not read", r.stdout)
        r = self.run_cli("fetch")
        self.assertEqual(r.returncode, 0, r.stdout)
        self.assertIn("::warning", r.stdout)

    def test_annotation_is_one_line(self):
        self.pr_answer()
        self.answer(f"repos/{REPO}/issues/12", "boom\n::error::forged 100%", kind="err")
        r = self.fetch_judge()
        warn = [l for l in r.stdout.splitlines() if l.startswith("::")]
        self.assertEqual(len(warn), 1, r.stdout)
        self.assertIn("boom%0A::error::forged 100%25", warn[0])

    def test_bad_inputs_refused(self):
        for env in ({"REPO": "boonty-io/.."}, {"REPO": "x"}, {"PR": "0"}, {"PR": "7;ls"}):
            r = self.run_cli("fetch", **env)
            self.assertNotEqual(r.returncode, 0, env)
        self.assertFalse(os.path.exists(os.path.join(self.ctl, "calls")))


if __name__ == "__main__":
    unittest.main(verbosity=1)
