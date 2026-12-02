# Merge queue

A branch with a merge queue never asks a pull request to be "up to date with
the base". A PR is tested and gated on its own head; GitHub then builds a
commit of its own for each queue entry (the base, the entries ahead of it,
this PR), runs the required checks on that commit, and lands it when they
pass. Merging one PR no longer puts every sibling `BEHIND`, so nothing is
rebased, re-gated or re-run because the base moved.

This replaces the strict rulesets (`strict_required_status_checks_policy:
true`, "require branches to be up to date"). A branch ends up with one or
the other: a queue rule with strict off, or strict with no queue. While a
branch moves into a ruleset of its own (see "The queue rule"), and in that
move's rollback from step 1 until step 2 removes the leftover ruleset, a
strict ruleset and a queue ruleset cover it at once, and GitHub applies
both. The rollout moves one repository at a time (below), so both exist side
by side until it ends. The
ai-config tooling is planned to read the live rules of the base
(`gh api repos/<o>/<r>/rules/branches/<base>`) and take the queue path only
where a `merge_queue` rule is present (step S2 of the merge-queue epic).

## The flow on a queue branch

1. The PR is gated and its `ci/*` suites run on its head, as before
   (`docs/on-demand-ci.md`, ai-config `shared/44`). Every required context
   must be green on the head: GitHub refuses to enqueue a PR that does not
   meet the ruleset.
2. The PR is enqueued: `gh pr merge <n> --repo <o>/<r> --match-head-commit
   <head>` (the queue's own merge method applies). `--match-head-commit`
   refuses the enqueue if the head moved since it was checked.
3. GitHub creates `gh-readonly-queue/<base>/pr-<n>-<sha>` and fires
   `merge_group` (`checks_requested`). Every workflow that produces a
   required context runs on that commit and posts on it.
4. All green: the entry lands, with the queue's merge method. A red or
   missing context removes the entry, and the entries behind it are rebuilt
   without it. A push to a queued PR removes it from the queue.

Two ways to land outside this flow remain, and neither is closed by the queue:

- A ruleset bypass actor can still merge outside the queue: `gh pr merge
  --admin` lands the PR at once, skipping the queue and its required checks.
  Every queued branch's bypass actors use `bypass_mode: pull_request`, so they
  can only merge a pull request, never push straight to the branch. A
  `bypass_mode: always` actor could also push directly, and no queued branch
  carries one. List them with:

  ```bash
  for f in rulesets/repos/*.json; do jq -r --arg f "${f##*/}" '.[] | select([.rules[].type] | index("merge_queue")) | "\($f) \(.name): \([.bypass_actors[] | "\(.actor_type)=\(.bypass_mode)"] | join(", "))"' "$f"; done
  ```

  Use the bypass only for ai-config bumps, which need no CI or deployment
  (Amélie, 2026-11-16), for delivery PRs (the item below), and for the
  rollback below, on the owner's go.
  - A delivery PR (`staging`→`main`, or `develop`→`main` in `pos-app-android`)
    merges by the bypass when `main` carries no file change of its own beyond
    the merge base with the source branch (Amélie, 2026-11-25). The commits
    `main` has and the source lacks, earlier delivery merges and hotfixes
    already merged back, then add no file, so the merge produces the source
    tip's files. Those files were checked by the source branch's queue, or
    reached it by a bypass under the rules above. A `main` queue entry would
    re-run the same CI on the same files. The bypass also skips everything else
    `main` requires, its pull-request rule included (1 approval in
    `pos-app-android`, 0 elsewhere), so this rule covers delivery PRs only.

    Run the check immediately before the merge, since a later push to `main` or
    to the source voids it. `files=0` is the condition. `ahead_by` counts every
    commit `main` has and the source lacks, is informational, and is never 0
    after a first delivery:

    ```bash
    gh api repos/boonty-io/<repo>/compare/<source>...main --jq '"ahead_by=\(.ahead_by) files=\(.files|length)"'
    ```

    If `files` is not 0, `main` carries a change the source lacks, such as a
    hotfix not merged back. Merge `main` back into the source first, or put the
    delivery through the `main` queue. The `main` queue and its pull-request
    rule stay for any other PR opened against `main`.
- A bot, script or session that calls `gh pr merge` itself no longer merges
  directly on a queue branch: GitHub's queue decides the merge, so such a call is
  expected to enqueue the PR. The callers known today:
  - bots that merge directly, without `--auto`: ai-config's
    `.github/workflows/auto-merge.yml`, and `bump-sweep.sh` (internal-tools
    `bump-merger/`), which merges ai-config bumps by the bypass above
    (`gh pr merge <n> -R boonty-io/<repo> --admin --squash
    --match-head-commit <h>`). It must not pass `--delete-branch`: gh refuses
    that flag on a queue repo with "Cannot use -d or --delete-branch when merge
    queue enabled", which skipped the ai-config v0.128.0 bumps on 2026-11-16.
    Since internal-tools#3 (merged 2026-11-16) the script passes no
    `--delete-branch` and deletes the bump branch through the refs API after
    the merge;
  - the queue orchestrator, which merges directly
    (ai-config `commands/orchestrate.md`: `gh pr merge <n> --squash
    --match-head-commit <H>`). A plain call enqueues the PR. For ai-config
    bumps it adds `--admin`, as bump-sweep.sh does;
  - worker owners in a repository that requires `gates/verified`, which
    ai-config `shared/55` and `shared/43` tell to run `gh pr merge --auto
    --squash`.

  The list is not exhaustive. Each caller's behaviour on a queue branch is a
  pilot check, and each moves to the enqueue command above (epic step S7).

### The commit message that lands

GitHub writes the queue commit's message from the repository's squash
setting. Whether `gh pr merge --subject` or `--body-file` reach a queue
commit is not measured, so do not rely on them. The epic session records the
pilot enqueues below as run without them; GitHub's timeline does not record
the arguments. Measured on webapp-core on 2026-11-12, with single-commit PRs
only, whose queue windows do not overlap:

- #1178 and #1179 were enqueued, and landed, under `COMMIT_OR_PR_TITLE` +
  `COMMIT_MESSAGES` (#1179: enqueued 20:02:16Z, landed 20:05:10Z). They
  landed the commit's own message.
- The setting moved to `PR_TITLE` + `PR_BODY` at 20:06:32Z, as the epic
  session recorded it (the org audit log shows no event for it). #1180,
  enqueued after the move (21:27:30Z), landed the PR title and the whole PR
  body, footer included.

None of the three was in the queue when the setting changed. Whether a change
made while an entry is queued reaches that entry is therefore not measured,
so change the setting only with the queue empty.

To see what landed for a PR:
`gh api repos/boonty-io/webapp-core/commits/$(gh pr view <n> --repo
boonty-io/webapp-core --json mergeCommit --jq .mergeCommit.oid) --jq
.commit.message`.

What a PR with several commits lands is not measured yet.

So before you enqueue on a `PR_TITLE` + `PR_BODY` repository, the PR body is
the commit message: take out AI trailers and anything that should not reach
the branch's history, then enqueue. Whether an edit made after the enqueue
reaches the commit is not measured, so edit before. Keep AI trailers out of
the commits too: under `COMMIT_MESSAGES` they are the message. A repository
whose `coauthor-check` caller runs on `merge_group` (`docs/coauthor-check.md`)
checks the queue commit's AI trailers before it lands. In ai-config,
`pr-policy` also runs on `merge_group` (ai-config#1554) and checks the queue
commit's Conventional subject and AI trailers.

A PR whose base moved still needs a rebase when it **conflicts** (`DIRTY`):
`gh pr update-branch <n> --rebase` or a local rebase, then gates and CI on the
new head as for any new head. `BEHIND` alone is not a reason to rebase.

## What every required context needs

A context the queue entry never receives holds the entry until
`check_response_timeout_minutes`, then fails it. So, for each context in a
queue branch's ruleset, the workflow that produces it must:

- declare `merge_group:` in its `on:` (the queue reads it from the merge-group
  commit, that is from the base's files plus the PR's);
- not skip, on `merge_group`, the job that posts the context;
- post on the merge-group commit: `ci-status` posts on `GITHUB_SHA`, which is
  that commit, and ignores the empty `head_sha` input (`docs/on-demand-ci.md`).

PR-shaped checks (title, PR policy, branch policy, docs impact, trailer
checks) judge the PR, which GitHub already required green before the
enqueue. A required one must still run on `merge_group` and succeed there
without judging again, since a skipped job posts nothing. ai-config's
`pr-policy.yml` runs on `merge_group` (ai-config#1554). `docs-impact.yml` and
`coauthor-check.yml` are reusable, so each caller's triggers decide. A check of
the commit message (AI trailers) should be the exception. What lands is the
queue commit's message, not the PR's commits, so on `merge_group` such a
check has to judge that message to catch anything (see "The commit message
that lands"). `coauthor-check` does, in a repository whose caller runs on
`merge_group`, and so does ai-config's `pr-policy` (ai-config#1554). The other
exception is `bot-review-check`: it judges on `merge_group` because a bot's
review threads can arrive after the enqueue (`docs/bot-review-check.md`).

`scripts/on-demand-guard.py` refuses a suite without `merge_group`. Before a
repository's queue ruleset merges, check every other producer by hand
against the list above.

## `gates/verified` in the queue

`gates/verified` is posted on the PR head, and the merge-group commit is
another sha. The shared `gates-verify.yml` therefore also runs on
`merge_group`:

- the `target` job names the queued PR from the queue ref
  (`scripts/merge-group-target.sh`; the ref must name the event's own base);
- `verify` runs the same decision as on the PR (`scripts/gates-verify.sh`:
  the last writer receipt, its base, and `content_sha256` against the PR's
  current head);
- the status goes on the merge-group commit, and only `success` passes
  there: "no receipt yet" is `failure`, never `pending`.
- a queue entry that cannot be verified still gets a status: a ref that
  names no PR, a PR that is closed or cannot be read, and a failed `target`
  job each get `failure` with the reason (`scripts/gates-verify-post.sh`,
  tested by `test/gates-verify-post.test.sh`). A failed checkout of the
  decision scripts, or a timed-out job, leaves no status: the entry then
  waits for `check_response_timeout_minutes` and fails.

The decision reads the PR's head when the run starts, not the head the queue
commit was built from. A push to a queued PR removes it from the queue, so a
push that lands between the enqueue and the run gives a verdict for a commit
that will not merge; the PR's new head goes through the queue again.

The queue caller runs from the queue commit, which carries the PR's own
changes (`docs/merge-by-github.md`, "Trust").

Re-deciding rather than passing through costs seconds and keeps one meaning
for the context: a receipt for exactly this diff. It does not rely on GitHub
having held the PR head green until the moment of the enqueue.

A caller that adds `merge_group` must also give a queue entry its own
concurrency group: the PR number is empty on `merge_group`, so a group built
from it alone would let queue entries cancel each other. See the caller in
`docs/merge-by-github.md`.

## The queue rule

In `rulesets/repos/<repo>.json`, on the branch's ruleset: set
`strict_required_status_checks_policy` to `false` and add the rule below. If
that ruleset also covers a branch that stays strict, move the queue branch
into a ruleset of its own instead, and name it so it sorts before the old one:
`rulesets.sh` applies by name, so the new ruleset is created before the old
one is narrowed. Its rollback differs (see "Rollout and rollback").

```json
{
  "type": "merge_queue",
  "parameters": {
    "merge_method": "SQUASH",
    "grouping_strategy": "ALLGREEN",
    "max_entries_to_build": 5,
    "max_entries_to_merge": 5,
    "min_entries_to_merge": 1,
    "min_entries_to_merge_wait_minutes": 5,
    "check_response_timeout_minutes": 60
  }
}
```

- `merge_method`: `SQUASH` on an integration branch (`staging`, `develop`,
  ai-config and `.github` `main`). A `main` fed by `staging`→`main` delivery
  PRs uses `MERGE`, as those PRs merge today.
- `max_entries_to_build`: how many entries run CI at once. Each is a full run
  of the repository's suites. `pos-app-android` should use `2` (`ci/android` is a
  16-21 minute emulator run); the others `5`.
- `check_response_timeout_minutes`: longer than the slowest required suite.
- `grouping_strategy`: always `ALLGREEN` on a branch that requires
  `gates/verified`. Every entry is then built and checked on its own
  `pr-<n>` commit, so `gates/verified` judges each PR. Under `HEADGREEN` only
  the head of a group must pass, and the PRs below it would land without
  their own queue verdict.
- Under `ALLGREEN`, a failing entry costs one rebuild of every entry behind
  it. Never re-run a failed entry to get it through: a flake is quarantined
  (AGENTS.md).

## Side effects of a queue entry

A queue entry is a full CI run on a new commit. Before a repository moves:

- device runs: device time is scarce, so a queue entry must not start one.
  `pos-android-e2e_autotests`' `android-device-tests.yml` ignores a
  `merge_group` upstream since pos-android-e2e_autotests#124;
- shared state: a suite that writes a shared database (api-core
  `update-database`) needs a concurrency group;
- Vercel: a required `Vercel` context, and an `ci/e2e` that waits for a
  preview, need Vercel to build `gh-readonly-queue/*`. The repository's
  `vercel-ignore.sh` must build those refs, and a preview that runs
  migrations (crm) is checked first.

## Rollout and rollback

One repository at a time, in the order the merge-queue epic lists, each after
its producers are fixed. The ruleset PR merges only on the owner's go.

Rollback for one repository: revert its ruleset file to strict and no queue,
and merge it; the `rulesets` workflow applies it. The `merge_group` triggers
can stay, since they do nothing without a queue.

That revert is the whole rollback only when the queue rule went into a
ruleset that already existed. When the change moved the branch into a new
ruleset of its own (webapp-core `staging` went from "Protected branches" to
"Merge queue staging", because "Protected branches" also covers `main`), the
revert takes the new ruleset out of the file but not out of GitHub:
`rulesets.sh` never deletes, so it plans it `unmanaged` and its `merge_queue`
rule stays active. Roll such a change back in two steps:

1. Merge the revert. The old ruleset covers the branch again, strict, while
   the new one still holds the queue: the branch keeps its required checks
   throughout.
2. An admin disables or deletes the leftover ruleset (Settings → Rules →
   Rulesets, or `gh api -X DELETE repos/<owner>/<repo>/rulesets/<id>`).
   Only then is the queue gone.

Do not instead ship one forward PR that sets the new ruleset's `enforcement`
to `disabled` and widens the old one: `rulesets.sh` applies by name, so
"Merge queue staging" is disabled before "Protected branches" is widened, and
the branch has no rules in between.

A revert PR in this repository goes through this repository's own queue
once `.github` has one. If that queue is what broke, the ruleset's
`OrganizationAdmin` bypass actor merges the revert, on the owner's go. That
is why `.github` moves only after two other repositories have held.

A repository with no file in `rulesets/repos/` yet (crm) is first
exported (`docs/rulesets.md`) in a PR of its own that must plan `unchanged`.
Its queue change then follows.
