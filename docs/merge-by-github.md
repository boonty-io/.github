# Merge by GitHub

A pull request merges itself once it is reviewed, gated and green. No session
has to stay alive for it, and nobody has to reach the queue orchestrator.

## The flow

1. The session runs the four Phase 5 gates as today, then
   `boonty-ai gate publish`. That posts, or updates, one PR comment that
   starts with `boonty-gates/v1`. The comment carries the head sha, the base,
   the content hash of the diff (`content_sha256`, from
   `scripts/gate-content-hash.sh`) and the four verdicts.
2. The session marks the PR ready. Once every required context is green on
   the head, it enqueues the PR: `gh pr merge <n> --repo <o>/<r>
   --match-head-commit <head>` on a branch with a merge queue
   (`docs/merge-queue.md`). On a branch still on a strict ruleset, it merges
   the same way once the head is up to date.
3. `gates-verify` runs on the comment and on every new head. It posts
   `gates/verified`:
   - `success` when the last-written receipt from someone with write, maintain
     or admin permission on the repository shows 4/4 `pass`, against the PR's
     current base, for the exact diff the head carries;
   - `failure` when a gate did not pass, the PR was retargeted, or any byte of
     the diff changed since the gates ran (whitespace included);
   - `pending` when no receipt exists yet.
4. Ready PRs run their `ci/*` suites on every new head (`docs/on-demand-ci.md`).
5. On a queue branch, GitHub runs the required checks again on the queue
   entry's own commit. `gates-verify` decides there too and posts
   `gates/verified` on that commit (`docs/merge-queue.md`). The entry lands
   once every check is green, plus the approval where the ruleset requires
   one.

**When the base moves.** On a queue branch, the base moving does nothing to
the PR: the queue tests the combination. A rebase is needed only when the PR
conflicts. On a strict branch, and after a conflict rebase,
`gh pr update-branch --rebase` gives the PR a new head and its CI re-runs on
its own. `gates/verified` stays green when the base
moved only on files the diff does not touch: every diffed file then has the
same two blob ids, so the hash is identical. If the base touched a file the
diff touches, the hash changes, the status turns red and the gates must run
again. This is close to the local patch-receipt rule but weaker in one way:
locally `claim-verifier` re-runs even on a disjoint base move, here nothing
re-runs.

**The hash.** Both sides run `scripts/gate-content-hash.sh` (ai-config's
`gate publish` runs the same command): the sha256 of
`git diff-tree -r -z --full-index --no-renames` over merge-base..head, that is
each diffed file's modes, full blob ids, status and path. Nothing is rendered
as text, so no diff option, git config, attribute or `GIT_DIFF_OPTS` can make
a developer's receipt unmatchable. Unlike `git patch-id --stable`, it does not
ignore whitespace.

**Trust.** The receipt is as trustworthy as today's local receipt files: a
person with write access could forge either. What changes is where it is
checked: on a PR event, from the default branch's workflow, against the diff
and base the PR has when the check runs. On a queue entry (`merge_group`) the
caller runs as it stands in the queue commit, which carries the PR's own
changes, so a PR that edits its caller changes what runs for its entry. That
is no wider than the gap below. The ruleset pins the context to GitHub Actions
(integration 15368). That stops a personal token or another App from posting
it, but not another workflow: anyone who can push a branch can add a workflow
that posts `gates/verified` with its own `GITHUB_TOKEN`. That is the same
trust level as forging a receipt, not a stronger one.

**Learnings PRs.** ai-config's learnings PRs (opened by `/close`) merge without
the four gates by rule, so they publish no receipt. With no writer's receipt
on the PR, `gates/verified` is `success` for such a PR when all of these hold,
read off the API and tied to the head the run checks:

- the repository is `boonty-io/ai-config`, the base is `main` and the head is
  a branch of that repository, not a fork;
- the title starts with `docs(shared-learnings): `;
- the file list is complete: its length equals GitHub's `changedFiles`, since
  the files endpoint stops at 3000;
- every path, and every path a file was renamed from, is one `.md` file
  directly under `shared-learnings/`, with no newline in it.

This is stricter than ai-config's own `auto-merge-eligible.sh`, which also
admits `docs:`/`chore:` titles and `shared/31-security-baseline.md`. A writer's
receipt on the PR always wins over the exemption. A failing receipt left on a
learnings PR keeps it red: delete that comment to fall back to the exemption.
The files endpoint reports paths, not file modes, so a symbolic link named
`shared-learnings/x.md` would match too. That needs write access and adds
nothing over the trust level above.

**crm release PRs.** crm's `release.yml` (crm D58) lands each release commit
through a PR that the boonty-automation App opens, so no gate runs on it. With
no writer's receipt on the PR, `gates/verified` is `success` for such a PR
when all of these hold, read off the API and tied to the head the run checks:

- the repository is `boonty-io/crm`, the base is `main`, the head is not a
  fork, and the author is `app/boonty-automation`, which only the App's token
  can be;
- the branch is `release/<digits>-<digits>` and the title is
  `chore(release): vX.Y.Z`;
- the file list is complete, has exactly one `package.json`, and no file is a
  rename;
- `package.json` changes one line, its `"version"`, to the title's version;
- `CHANGELOG.md` only gains lines, among them the `## X.Y.Z ` heading;
- `src/lib/whats-new.json`, if present, only gains lines;
- every other file is a `changes/**.md` fragment (never `changes/README.md`)
  that is removed.

A writer can push to the App's branch. The shape limits what that gets past
review to text added to `CHANGELOG.md` and `src/lib/whats-new.json`. That is
the residual risk, and the same trust level as above.

**Lean receipts.** A docs-only PR on ai-config's lean lane (`shared/45`)
carries `code-review` only. From boonty-io/ai-config#1520 on, `boonty-ai gate
publish` posts a receipt for it with `"roster": "lean"` and
`"gates": {"code-review": "pass"}`. That receipt is never counted as the four
gates. It gives `success` only when:

- its gates are exactly that one pass;
- its base and `content_sha256` match the PR, as for a full receipt;
- `scripts/lean-diff-ok.sh` measures merge-base..head as docs-only.

That script accepts only paths on ai-config's lean list (`docs/**/*.md`,
`shared-learnings/*.md`, `README.md`, `CONTRIBUTING.md`), with no nested
`CLAUDE.md`, `CLAUDE.local.md` or `AGENTS.md` in any case, and only regular,
non-executable files. It runs with replace refs and grafts switched off. Its
rules are copies of ai-config `scripts/gate.ts` `LEAN_SAFE_PATHS`,
`LEAN_NEVER_PATHS` and `LEAN_MODES`, kept in step by hand. This measure is the
authority: the receipt's own claim does not count. The status only keeps the
required check from blocking the merge. ai-config's review hook
(`hooks/pr-gates-before-review.sh`, "THE LEAN RECEIPT": the lean roster
"counts only on `gh pr ready`, never `gh pr merge`") stops an agent from
merging, so a human merges the PR.

**Bump PRs.** The `chore(deps): bump @boonty-io/ai-config to vX.Y.Z` PRs that
ai-config's dispatch opens carry no receipt. With no writer's receipt,
`gates/verified` is `success` for such a PR only when all of these hold:

- the title and the head branch (`chore/bump-ai-config-vX.Y.Z`) name the same
  version, or the head branch is the stable `chore/bump-ai-config-latest` that
  the daily dispatch updates in place (the title alone names the version); the
  head is not a fork, and the repository is neither ai-config nor this one.
  On the stable branch the dispatch rewrites the title on every push; a stale
  title names a version the content does not reproduce, so it stays `pending`;
- `scripts/bump-reproduces.sh` exits 0:
  - the version is newer than both the merge base's and the base tip's;
  - `package.json`, `pnpm-lock.yaml` and `pnpm-workspace.yaml` equal their
    merge-base copies byte for byte, once the ai-config version strings are
    normalised;
  - the lockfile pins the GitHub Packages tarball, and its integrity equals
    the registry's;
  - the published release's own `boonty-ai sync`, run with an emptied
    environment in a scratch worktree at the merge base, reproduces every
    other file of the head exactly. It runs in a job of its own (`bump`), on
    its own runner, whose token cannot post a status (`contents`,
    `pull-requests` and `packages`, all read); the registry userconfig is
    deleted before `sync` starts. `verify` holds `statuses: write` and takes
    the `bump` verdict only for the head it verifies itself.

Nothing from the PR is executed: the PR's files are read as data, and `sync`
comes from the published package, which was gated in ai-config. A change in
ai-config's own dependencies, or any edit beyond the version, leaves the PR
`pending`, to be merged by hand. Every caller must grant `packages: read` (see
step 1 below) before this workflow requests it, or the workflow fails at startup.

**Where it is required.** Require `gates/verified` on each repository's
integration branch only (`staging`; `main` for ai-config, this repository,
pos-android-e2e_autotests and github-delivery; `develop` for pos-app-android). Never require it
on a `main` that a `staging`→`main` delivery PR feeds: there is no delivery
exemption, so the delivery PR would wait forever. A consequence, by design:
hotfix PRs into such a `main` are not held by this check.

## Enabling it in a repository

1. Add `.github/workflows/gates-verify.yml`:

   ```yaml
   name: gates-verify
   on:
     pull_request_target:
       types: [opened, reopened, synchronize, ready_for_review, edited]
     issue_comment:
       types: [created, edited]
     merge_group:
   permissions: {}
   concurrency:
     # A comment that is not a receipt gets a group of its own, so it can never
     # cancel the run of a new head and then skip its own job. A queue entry has
     # no PR number: it is grouped by its own commit, so entries never cancel
     # each other.
     group: gates-verify-${{ github.event_name == 'merge_group' && github.event.merge_group.head_sha || github.event.pull_request.number || github.event.issue.number }}-${{ (github.event_name == 'issue_comment' && !startsWith(github.event.comment.body, 'boonty-gates/v1')) && github.run_id || 'verify' }}
     cancel-in-progress: true
   jobs:
     verify:
       if: github.event_name == 'pull_request_target' || github.event_name == 'merge_group' || (github.event.issue.pull_request && startsWith(github.event.comment.body, 'boonty-gates/v1'))
       uses: boonty-io/.github/.github/workflows/gates-verify.yml@<sha> # main
       permissions: { contents: read, pull-requests: read, statuses: write, packages: read }
   ```

   `issue_comment` and `pull_request_target` run from the default branch, so
   the caller takes effect once it is on `main`. `merge_group` runs the file
   as it stands in the queue entry's commit: the base's file, plus any change
   the queued PR makes to it ("Trust" above).
2. In `rulesets/repos/<repo>.json`, add
   `{"context": "gates/verified", "integration_id": 15368}` to the required
   checks of the integration branch only ("Where it is required" above). Do
   it after step 1 has reached `main`, or every PR waits on a status nobody
   posts.
3. Add the merge queue to that branch's ruleset (`docs/merge-queue.md`).
   **Allow auto-merge** stays off: the enqueue is the merge path.

## What the queue orchestrator still does

It verifies a PR (`queue-orchestrator verify-merge`) and enqueues it. It no
longer rebases PRs because the base moved. It keeps the cross-PR view:
overlaps, merge order between dependent PRs, stale drafts. A dependent PR
stays draft until the PR it depends on has merged, so the queue cannot land
the two in the wrong order.
