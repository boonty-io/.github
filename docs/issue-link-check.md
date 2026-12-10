# Backlog issue link check (`issue-link-check.yml`)

Every pull request names the backlog issue it answers (ai-config `shared/60-backlog-issue-first.md`): its body carries `Issue: boonty-io/<repo>#<n>`, or a `Refs:`, `Closes:` or `Fixes:` line, naming an issue that exists. Claude Code sessions are held to this by ai-config's gate runner, which withholds the review roster until the issue can be read. This check covers every pull request, including those opened by people outside Claude Code.

It is **warn-only** for now. A missing or unreadable issue is a warning annotation, and the check passes. It is not a required context in any `rulesets/repos/*.json`.

## Wiring

Copy [`templates/issue-link-check.yml`](../templates/issue-link-check.yml) into the repo's `.github/workflows/` and pin the `uses:` commit. It runs on `pull_request` `opened`, `edited`, `synchronize` and `reopened`. `edited` makes a body change re-run the check. This repository calls it from `.github/workflows/issue-link.yml`.

Inputs:
- `enforce` (boolean, default `false`): fail the check when the verdict is a fail or unknown.
- `runs_on` (default `"ubuntu-latest"`): the runner, as in the other shared workflows.

## What it checks

[`scripts/issue-link-check.py`](../scripts/issue-link-check.py) reads the PR and its file list live with `gh api`. It parses the body the way ai-config's `scripts/issue-link.ts` does:

- A claim is a line starting `Issue:`, `Ref:`, `Refs:`, `Closes:` or `Fixes:`. The colon is required, and list and quote markers before it are allowed. Lines inside code fences (```` ``` ```` or `~~~`) and HTML comments are ignored.
- A ref is one of:
  - `https://github.com/boonty-io/<repo>/issues/<n>`
  - `boonty-io/<repo>#<n>`
  - `#<n>`, meaning this repository.

  A repo segment of `.` or `..` is not a ref. An owner other than `boonty-io` is not a ref.
- The verdict:

| Verdict | When |
| --- | --- |
| pass | The first ref that reads as an issue. |
| fail | No ref; `Issue: pending`; the only refs are absent or are pull requests; `Issue: none (housekeeping)` on a diff outside `shared-learnings/` and `docs/projects/`. |
| unknown | A ref that could not be read; a ref in another repository that answers 404 (see below); a body or file list that could not be read. |
| exempt | See the exemptions below. |

**Other repositories.** The job's token reads only the calling repository and public ones. So a ref to another private boonty-io repository answers 404 whether or not the issue exists, and the check reports it as **unknown**, not a fail. Making the check required needs a token that can read every boonty-io repository first (see "Making it required").

A pass proves that the issue exists, not that it is the right one.

## Exemptions

The exemptions are the same set as shared/60 and the gate runner's `prExemption`:

- **Dependency bots:** the author is `dependabot[bot]` or `renovate[bot]` and the account type is `Bot`. `claude[bot]`, `github-actions[bot]` and every other bot are **not** exempt.
- **Delivery:** head `staging` or `develop`, base `main`.
- **Learnings:**
  - the title starts with `docs(shared-learnings):`;
  - every changed path is a `shared-learnings/*.md` file, one level deep. The file list includes the old path of a rename, so a file moved in from elsewhere voids the exemption.
- **ai-config bump:**
  - the title is `chore(deps): bump @boonty-io/ai-config to vX.Y.Z`;
  - the head branch is `chore/bump-ai-config-latest`, or the legacy `chore/bump-ai-config-vX.Y.Z` with the same version;
  - the base is `staging`, `develop` or `main`;
  - **and** the base commit's own classifier (`.claude/hooks/ai-config-only-change.sh`, run by [`scripts/ai-config-only.sh`](../scripts/ai-config-only.sh)) accepts the range.

  This content pin is the classifier's, not the gate runner's `isBumpPr`. The classifier accepts only ai-config-owned paths, `package.json` lines that are the `@boonty-io/ai-config` entry, and the lockfile closure. It does not check that the new range is the version the title names, which `isBumpPr` does. A base without the classifier gives no exemption.
- **Housekeeping:** `Issue: none (housekeeping)` on a diff under `shared-learnings/` or `docs/projects/` only.

The delivery, learnings and bump exemptions do not apply to a PR from a fork. A file list of 3000 entries or more (the API's cap) counts as unreadable, so neither path exemption applies.

## Why it can be trusted

- **Read-only.** It runs on `pull_request` with `contents`, `issues` and `pull-requests` read, and no secrets. A fork PR gets no more.
- **Live, not the event.** The body, title, author and branches are read from the API when the job runs.
- **No PR code runs.** The scripts come from this repository, at the workflow's own commit. Only a bump candidate checks out the caller's history, and that only lets the base commit's classifier run.
- **No interpolation.** Values reach the scripts through `env:`, never through `${{ }}` in a `run:`. The body is parsed in Python and never reaches a shell.
- **No stale verdicts.** Runs are grouped per PR with `cancel-in-progress`, so an older run cannot finish after a newer one.

Tests: `test/issue-link-check.test.py` covers:
- the parser: keywords, the colon, fences, comments, CRLF, ref shapes, dot segments, ASCII digits and the digit cap;
- the verdicts and every exemption;
- the two CLI steps against a stub `gh`: warn-only, `enforce`, read failures, pagination, renames and the file-list cap.

## Making it required (phase 2)

Only after one week of warn-only runs, and once Amélie has confirmed:

1. Give the check a token that reads every boonty-io repository, for example a GitHub App installation token, so a cross-repository ref is a pass or a fail, never unknown.
2. Add `merge_group` support. A required context must report on the queue's own commit, so the workflow must find the PR from the queue entry.
3. Set `enforce: true` in each caller. Add `issue-link-check` as a required context in that repository's `rulesets/repos/<repo>.json`.
