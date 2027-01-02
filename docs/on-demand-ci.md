# On-demand CI

CI runs on a pull request when it is requested or ready for review, once more in the merge
queue, and never on a plain push. This document is the contract every
`boonty-io` repository follows; `.github/workflows/ci-request.yml` in this
repository implements the request half.

## Events

| Event | What runs | Where |
| --- | --- | --- |
| push to a branch without a PR | nothing | — |
| PR labelled `ci:run`, or `/ci` comment by an org member | every suite the repo lists, except one that already passed or is running on this head (`/ci force` runs it anyway) | dispatched on the PR head |
| PR marked ready for review, or opened, reopened or pushed to while non-draft (five-type trigger set only) | every suite, unless this head was already dispatched | dispatched on the PR head |
| draft PR opened, reopened, or pushed to | no suite — with `ci-hint.yml`, a pending "Not run yet" line per required context | — |
| `merge_group` | every suite once more before landing | merge queue |
| push to `staging` / `main` | build / deploy workflows only | — |
| `workflow_dispatch` | any single suite, by hand | — |

Drafts never run on their own: a PR is marked ready when it is ready to be
reviewed, and from then on CI runs on every new head, so a rebase onto a
moved base or a fix pushed after review is tested without a label (consumers
on the five-type trigger set below). Marking a draft ready after its head was already requested (the AI
flow flips to ready once green) does not run it twice: the request is skipped
when the head sha already has a `workflow_dispatch` run, finished or not. A
failed head is not re-run by flipping; request it again. Dependabot and fork
PRs are skipped (read-only token); request them by label or `/ci`.

A label or `/ci` does not pay twice for the same commit either. Before it
dispatches a suite, `ci-request.yml` reads that suite's `workflow_dispatch`
runs on the PR head (`scripts/ci-request-already-ran.sh`, tested by
`test/ci-request-already-ran.test.sh` and `test/ci-request-dispatch.test.sh`):

- a run still queued or in progress (created in the last 6 hours; an older one
  is stuck, for example with no runner, and does not count), or a newest run
  that succeeded: the suite is not dispatched, and one PR comment links those
  runs;
- no run on this head (a new push or a rebase: new code), or a newest run that
  failed, was cancelled or never started: the suite is dispatched as before;
- the runs cannot be read: the suite is dispatched (a wasted run costs less than
  a suite that never runs).

So after one suite fails, `/ci` re-runs that suite and leaves the ones that
passed. `/ci force` (or `/ci force tests.yml`) from an org member dispatches
regardless, for a suite that passed but should run again, such as one that
depends on outside state. A new commit with the same tree as one that passed
(an amended message, an empty commit) is still a new head and runs: its
statuses live on the old commit.

Limits, by design:

- the skip trusts a run's conclusion. Every suite posts its own `ci/*` verdict
  (the guard checks that), so a run that succeeded has posted `success`; a
  suite that exits green after posting `failure` would read as passed, and
  `/ci force` re-runs it;
- runs are matched on the head commit, not on the PR: two PRs with the same head
  (a stacked PR) share one verdict, as they share the commit statuses;
- two requests seconds apart can both dispatch: a dispatched run shows in the
  API a few seconds after `gh workflow run` returns. The consumer's `request`
  concurrency group already runs requests for one PR one after the other,
  which leaves only that window;
- the `ready` path is unchanged: marking a PR ready never re-runs a head that
  was dispatched before, even one that failed. A label or `/ci` re-runs the
  failed suites.

### Opt-in: make every required line say something (`ci-hint.yml`)

Without it, an unrequested context and a running one both read "Expected —
Waiting for status to be reported", with nothing to click: a suite posts its
`ci/*` status only when it ends. A consumer that opts in gets, per context it
lists:

- on a new head that is not a request: PENDING "Not run yet: add the ci:run
  label or comment /ci" (on a draft, "mark the PR ready, " comes first),
  linking here. It never overwrites a status already on the head;
- on a full request (label, `/ci`, PR marked ready, new head on a ready PR): PENDING "Requested:
  running", linking the head branch's dispatched runs, so the line is
  clickable while the suite runs. It never overwrites a status posted after
  the request, and on "ready" never a real verdict (nothing is dispatched for
  a head that already ran). On a label or `/ci` it never overwrites a real
  verdict either: `ci-request.yml` may skip that suite as passed or running, and
  the hint cannot tell which suite a context belongs to, so a failed line keeps
  reading "failed" until the re-run posts. `/ci force` dispatches every suite
  and overwrites. A partial `/ci tests.yml` posts no running line; it only
  withdraws an earlier ai-config-only skip (below).

The suite's own `ci-status` step replaces the line with the verdict; a pending
line never satisfies a required check (the opt-in ai-config-only skip below
is the one `success` the hint posts). The per-context rule is
`scripts/ci-hint-should-post.sh` (tested by `test/ci-hint-should-post.test.sh`).

It is a separate reusable workflow because it needs `statuses: write`: a
reusable workflow cannot ask for more than its caller grants, so putting it in
`ci-request.yml` would break every consumer that has not opted in.

The caller to copy is [`templates/ci-request.yml`](../templates/ci-request.yml):
both trigger sets, the `ci-hint.yml` job, and the concurrency group.

### Opt-in: ai-config-only pull requests

An `@boonty-io/ai-config` bump changes coding-tool files only, so it need not
pay for the suites and the E2E runs on the pull request. A consumer opts in on
its caller, with the hint job waiting for the request job:

```yaml
  request:
    with:
      workflows: tests.yml,ci.yml,ai-config-verify.yml
      ai-config-only-workflows: ai-config-verify.yml       # still dispatched
  hint:
    needs: request
    with:
      contexts: ci/tests,ci/build,ci/verify
      ai-config-only-contexts: ci/tests,ci/build           # the contexts of the suites left out
      ai-config-only-sha: ${{ needs.request.outputs.ai-config-only-sha }}
```

**Classified once, in `ci-request.yml`.** On a full, unforced request (label,
`/ci`, ready PR) it resolves the PR head once, checks the PR out at that sha
(full history) and runs `scripts/ai-config-only.sh <base> <head>` (tested by
`test/ai-config-only.test.sh`). The ownership list is not in this repository:
the script runs the base commit's copy of ai-config's classifier,
`.claude/hooks/ai-config-only-change.sh`, on the range from the merge base of
`origin/<base>` and the head, as ai-config's `ai-config-only-change` action
does for a dispatched suite. When it accepts the range, `ci-request.yml`
dispatches only `ai-config-only-workflows` and outputs that head as
`ai-config-only-sha`. It does not narrow, and dispatches every suite, when
the subset lacks `ai-config-verify.yml` or would leave out a workflow whose
name matches `security`, `audit`, `secret`, `scan`, `codeql`, `gitleaks`,
`dependency`, `trivy`, `snyk`, `sast`, `osv` or `sonar`.

**`ci-hint.yml` only follows.** It posts `success` "Skipped: only
ai-config-owned files changed" on each of `ai-config-only-contexts` that has
no verdict yet, and only when `ai-config-only-sha` equals the PR head it reads
itself on a full, unforced request: a head that moved in between gets
nothing. Just before each of those POSTs it reads the head and that context's
latest status again, and posts only if neither changed since the run started,
so a faster `/ci force` or label run that reset the line wins. Its job runs
requests on one PR one after the other (concurrency group per PR, never
cancelled); GitHub keeps one queued run per group, so a newer request can
replace a queued one, and the re-read covers that order too.

`ai-config-only-contexts` is an allowlist: every entry must be `ci/<kind>` with
kind `unit`, `integration`, `e2e`, `build`, `legacy`, `preview`, `tests` or
`checks`. One entry outside it voids the skip entirely. A name matching the
workflow patterns above, `verify` or `ai-config` is refused as well, as a
second layer. The real control is the list itself: the consumer writes it in
its caller, which the default branch holds (see "Who can set the inputs").

**ai-config-verify always runs and is never skipped.** `ci-request.yml`
narrows only to a subset that includes `ai-config-verify.yml`, and the context
that workflow reports (`ci/verify` in webapp-admin and api-webapp,
`ci/ai-config` in api-pos) is never in the allowlist, so a skipped list that
names it voids the skip. Its verdict is therefore always a real run.

**A skip never outlives its decision.** Statuses are per commit, so a new push
starts with none. On the same head, any later label, `/ci`, `/ci force` or
`/ci <workflows>` request that is not a confirmed ai-config-only one sets each
earlier "Skipped" line back to pending ("Requested: running", or "Not run
yet" for a partial request), and the suites' own verdicts replace it. "Ready"
leaves it, as it dispatches nothing on a head that already ran. So a partial
`/ci <workflows>` on a bump PR turns every skipped line back to pending, and
the lines whose suites it did not run stay pending until a full `/ci` or the
label.

**It fails closed.** No merge base, a head that does not resolve, a base with
no copy or an empty copy of the classifier, and every refusal of the
classifier (a path it does not own, a merge head, a `pnpm-lock.yaml` change
without the `package.json` line, or one that moves any package outside
ai-config's own closure) read "not ai-config-only", and every suite runs. A PR
that edits the classifier is judged by the copy it replaces, and
`ai-config-verify` fails an edited copy: keep it required.

**Who can set the inputs.** `issue_comment` runs the caller from the default
branch. `pull_request` events (labeled, opened, reopened, synchronize,
ready_for_review) run the caller from the PR's merge commit, so a PR can set
the inputs, but only by editing its own `.github/workflows/ci-request.yml`,
which no ai-config-owned path covers: that PR is never ai-config-only. A
writer who edits workflows could post statuses without this feature anyway.
`merge_group` and `push` never start `ci-request.yml`.

The classifier tests (`test/ai-config-only.test.sh`) run against a pinned
copy of ai-config's classifier, `test/fixtures/ai-config-classifier/`, whose
ai-config blob and sha256 the test checks. Whoever changes ai-config's
`hooks/ai-config-only-change.sh` refreshes that copy and both lines in a
boonty-io/.github PR; until then the tests exercise the older list, while consumers
always run their own base copy.

Not covered here, per consumer:

- `merge_group` runs every suite again. A queue-merged bump still pays once,
  unless the suite classifies its own `merge_group` run (ai-config's
  `ai-config-only-change` action, as crm's `checks.yml` does).
- Vercel previews and deploys are the project's `ignoreCommand` (ai-config
  shared/42, "Not a hook", call site 1), which this repository does not run.

### Opt-in: suites chained on a dispatched one (`workflow_run`)

GitHub raises no `workflow_run` event for a run started with the job's
`GITHUB_TOKEN`. A suite that starts `on: workflow_run` of a dispatched suite
(the device tests after "Android Mobile Tests") therefore never runs when the
dispatch came from `ci-request.yml` (boonty-io/.github#74). A caller that has
such a chain passes a GitHub App installed on its repository with Actions read
and write. The repository secrets are named `DISPATCH_APP_CLIENT_ID` and
`DISPATCH_APP_PRIVATE_KEY` (pos-android-e2e_autotests, a dedicated App with
Actions read and write only):

```yaml
  request:
    uses: boonty-io/.github/.github/workflows/ci-request.yml@<sha> # main
    secrets:
      dispatch-app-client-id: ${{ secrets.DISPATCH_APP_CLIENT_ID }}
      dispatch-app-private-key: ${{ secrets.DISPATCH_APP_PRIVATE_KEY }}
```

Map the two secrets by name. Never `secrets: inherit`: it would hand the
reusable workflow every secret of the caller, not just these two.

The App token is minted only for a request that dispatches, is scoped to the
calling repository and to `actions: write`, and is used by `gh workflow run`
alone: reading earlier runs and commenting on the PR keep `GITHUB_TOKEN`
(`test/ci-request-dispatch.test.sh`). A caller that passes neither secret
dispatches with `GITHUB_TOKEN`, as before. Pass both: either one alone turns
the step on, and minting then fails for want of the other, so half a
configuration fails the request instead of silently keeping `GITHUB_TOKEN`.

### Prefilter: non-requests bill nothing

Every label, every PR comment and every issue comment starts a `ci-request` run. Without a job
`if:`, each one ran both jobs on `ubuntu-latest` only for
`ci-request-decide.sh` to answer "not a request". The template's jobs carry
one `if:` that skips them, so the run bills nothing, unless the event is a
`pull_request` other than `labeled`, the `ci:run` label, or a PR comment
starting with `/ci`. It is a superset of the decision script, which still
decides: `test/ci-request-prefilter.test.py` evaluates the template's
expression against every decision fixture and fails if a request or a hint
would be skipped.

A skipped run still joins the workflow's concurrency group, and a group keeps
one pending run, so skipped runs queue in their own `'noop'` slot: in the
request slot one would replace a queued `ci:run`.

`issue_comment` runs read the workflow file on the default branch, so on a
gitflow repo the comment half of the saving starts only when the change
reaches `main`.

The guard accepts exactly `[labeled]` (label and `/ci` only: no auto-run on
ready, no hint) or the template's five-type set, and with the latter requires one
`ci-hint.yml` job with `contexts`, `statuses: write`, `contents: read` and
`pull-requests: read`. If it sets a workflow `concurrency`, the group must
split on `github.event.action` into `'hint'` and `'request'` (the template's prefilter adds a third, `'noop'`), and
`cancel-in-progress` must not be a bare `true`. A consumer still on
`[labeled]` keeps working unchanged.

`/ci` alone dispatches every listed suite that has not passed on the head; `/ci tests.yml` dispatches one;
`/ci force` and `/ci force tests.yml` skip that check. A
name that is not in the repo's list is refused. Only `OWNER`, `MEMBER` and
`COLLABORATOR` comment authors are honoured. The label is removed as soon as
the request is taken, so applying it again requests another run.

## Why dispatch, not `pull_request: types: [labeled]`

A suite that fires on `labeled` fires on every label. Its jobs `if:`-skip,
and a skipped required check counts as a pass, so adding `dependencies` to a
PR would turn the whole suite green without running anything. That is the
failure mode the consumer-side guards (api-webapp
`scripts/assert-tests-workflow-honest.ts`, api-pos
`assert-pr-gates-unfiltered.sh`, webapp-admin
`workflow-pr-gates-unfiltered.test.ts`) exist to refuse.

With dispatch, a non-request produces **no run at all**. The required
contexts stay `expected` on the sha until a real request runs them, which
is exactly the visible "not ready" signal. Commit statuses and check runs
are per sha, so any push after a green run voids it without extra logic.

## Reporting the verdict: a commit status, not the check run

A run started by `workflow_dispatch` creates check runs on the commit, but
GitHub's pull-request rollup — the merge box, `gh pr checks`, and what a
ruleset evaluates — lists only suites started by `pull_request`, `push` or
`merge_group`. Measured on api-webapp#1529: 11 check suites on the head
commit, 5 in the rollup. So each suite's verdict job ends with the shared
`ci-status` action, which posts a commit status (`ci/tests`, `ci/build`,
`ci/verify`) that the rollup does show and a ruleset can require:

```yaml
  tests-complete:
    permissions:
      statuses: write
    steps:
      - name: Verdict
        run: …            # exits 1 when a required suite did not pass
      - if: always()
        uses: boonty-io/.github/.github/actions/ci-status@<sha> # main
        with:
          context: ci/tests
          job-status: ${{ job.status }}
          head-sha: ${{ inputs.head_sha }}
```

The status is `success` only when every step before it passed. When the
workflow never runs, nothing is posted and the context stays `expected`.
When the branch moved between the request and the run, the status is
`failure` with "request again".

## What a suite workflow must declare

```yaml
on:
  workflow_dispatch:
    inputs:
      pr:       { description: Pull request number,      required: false, type: string }
      base:     { description: Base branch of the PR,    required: false, type: string }
      head_sha: { description: Head sha when requested,  required: false, type: string }
      runner:   { description: github | blacksmith | macmini | deskmini, required: false, type: string, default: '' }
  merge_group:
```

Inside the suite: the `changes` job (dorny/paths-filter) passes
`base: ${{ inputs.base }}` on `workflow_dispatch` and needs `fetch-depth: 0`
there; `merge_group` is supported natively. **Before** paths-filter, a
`verify-request` step resolves the PR (`gh pr view`) and fails the job when
its base is not `inputs.base` or its head is not the commit checked out —
otherwise anyone with write access could dispatch the suite by hand with
`base=<head sha>`, get an empty diff, and certify a code commit as docs-only. Heavy jobs use
`runs-on: ${{ inputs.runner == 'github' && 'ubuntu-latest' || '<blacksmith label>' }}`
so a runner-specific failure can be reproduced on the other pool. A job that
can also run on the self-hosted runners (the Mac mini, arm64 Linux, and the
deskmini, x64 Linux; see "Runner routing") adds their arms in front, so an empty or
unknown `runner` still lands on Blacksmith:

```yaml
runs-on: ${{ inputs.runner == 'macmini' && fromJSON('{"group":"macmini","labels":["self-hosted","macmini-linux"]}') || (inputs.runner == 'deskmini' && fromJSON('{"group":"deskmini","labels":["self-hosted","deskmini-linux"]}') || (inputs.runner == 'github' && 'ubuntu-latest' || '<blacksmith label>')) }}
```

Use the shared verifier rather than a local copy:

```yaml
      - uses: actions/checkout@<sha>          # first: the guard refuses the reverse order
      - id: verify-request
        if: github.event_name == 'workflow_dispatch'
        uses: boonty-io/.github/.github/actions/verify-ci-request@<sha> # main
        with:
          pr: ${{ inputs.pr }}
          base: ${{ inputs.base }}
          head_sha: ${{ inputs.head_sha }}
```

The job needs `permissions: pull-requests: read`.

## Keeping it honest: the guard

One suite in each consumer calls `.github/workflows/on-demand-guard.yml` as a
job its verdict depends on. `scripts/on-demand-guard.py` refuses a suite back on
`pull_request`/`pull_request_target` or on an unfiltered `push`, a missing
dispatch input or `merge_group`, a missing or misplaced verify step, a missing
`ci-status`, a status-posting workflow absent from `ci-request.yml`, and more
than one `boonty-io/.github` ref. Lightweight PR-shaped checks (title, commit
policy, docs impact) are not suites and may stay on `pull_request`.

## Pinning `boonty-io/.github`

A consumer pins every `boonty-io/.github` reference (shared workflows and
actions) to one commit of `main`, written `@<sha> # main`. A merge here then
changes no consumer's CI until that consumer takes the new commit. Every shared
workflow here that checks out this repository takes its scripts at
`job.workflow_sha`, the commit the `uses:` line names, and fails when that
property is empty. A step that runs after a failure (`!cancelled()`) also
requires a non-empty `job.workflow_sha`, so nothing runs from the default
branch (`test/shared-workflows-own-commit.test.sh`). They take no
`shared_ref` input any more: a caller that still passes one fails to start
with an unknown input. To test a branch of this repository from a consumer,
point the `uses:` lines at that branch: the scripts follow the `uses:` ref.

This repository moves the pins. `pin-bump.yml` runs once a day (and by
hand, `workflow_dispatch`, for a fix that should not wait). For each consumer
in its matrix it opens or updates one PR, from the stable branch
`chore/bump-boonty-github`, titled
`chore(ci): bump boonty-io/.github to <sha>`, that moves every pin in
`.github/workflows/` and `.github/actions/` to the head of `main`
(`scripts/pin-bump.sh`). Only the pin lines change, only forward, and only to
a commit on `main`. A consumer already current gets nothing; one whose pins
name more than one sha is refused and reported, never fixed. A stable branch
carrying a commit the App did not make is left alone
(`scripts/pin-bump-plan.sh`). When the base already pins the head of `main`,
for example after a hand bump, an open bump PR from the stable branch is closed
with a comment, unless the branch carries a commit the App did not make; the
next bump reuses the branch and opens a new PR. A new
consumer is added to the workflow's matrix
and to `test/pin-bump-workflow.test.sh`.

Such a PR needs no gate receipt: `gates-verify` passes it when the server
reproduces it. Its `bump` job checks that the title names one full sha, the
branch is exactly `chore/bump-boonty-github` and the head is not a fork, then
runs `scripts/pin-bump-reproduces.sh`: on the merge base of the PR, with the
base's pins unchanged since, `pin-bump.sh` to that sha must give the head's
tree byte for byte (`scripts/gates-verify.sh` `exempt_pin_bump`). Any other
change on the branch, a base that moved its own pins, or a sha off `main`
leaves the PR to the four gates. `gates-verify` runs at the consumer's pinned
commit, so a consumer's first bump PR after this rule landed on `main` still
runs the old `gates-verify` and needs the gates by hand; every later one is
exempt.

The exemption covers `gates/verified` only. A bump PR still needs every other
check its repository requires, the `ci/*` suites included. For an audit, each
exempted PR's `gates/verified` description names the sha's first 12
characters, and the PR body links
the run that opened it and the compare range; the code at that sha reached
`main` here through its own PR. The exemption has no expiry:
it holds as long as `scripts/gates-verify.sh` carries `exempt_pin_bump`.

The workflow mints a boonty-automation token scoped to one consumer, with the
App key read in the `pin-bump` environment, restricted to `main`. The App must
be installed on every consumer in the matrix. A consumer needs no Dependabot
group for these pins; a `boonty-io-github` group it still carries can go.

## Runner routing (static tier)

- PR-glue jobs of the shared workflows (gates-verify `target` and `verify`,
  ci-request, ci-hint, base-guard, bot-review-check, coauthor-check,
  issue-link-check, pr-status, the claude-security issue filer) →
  `ubuntu-slim`: 1 vCPU in a container, no Docker, a 15-minute job cap, at a
  third of the 2-core per-minute price. Each finishes in seconds and bills
  one minute. `test/slim-runner-jobs.test.sh` holds the list and the limits.
- Other short jobs (lint, typecheck, unit ≤ 5 min, actionlint, audit, the
  suites' verdict jobs) →
  `ubuntu-latest`. The org's Enterprise plan includes 50,000 minutes/month
  and after the Blacksmith move the org uses ~25,000; the GitHub minute is
  free, the 2× speed-up saves seconds.
- Heavy jobs (integration, e2e, Android assemble, anything > 5 min or
  cache-bound) → `blacksmith-4vcpu-ubuntu-2404` (or the `-arm` variant for
  Node-only repos; ARM is 0.625 of the x64 price). Public repos stay on
  `ubuntu-latest`.
- `runner=macmini` (never the default) → the `macmini` runner group:
  ephemeral arm64 Linux runners on a self-hosted Mac mini, two jobs at a time,
  shared with local `boonty-ai ci:remote` runs. A job lands there only when its
  `runs-on` carries the macmini arm and the dispatch passes `runner=macmini`.
  That is a convention, not a control: the group is not restricted to
  workflows, so it admits any workflow of the internal repos it lists, and
  never a public repo. A job sent there waits for the mini. Nothing falls back
  to Blacksmith when the mini is down, or when the repo is not in the group
  and in ci-runners' `repos` list.
  - Each runner has its own Docker engine, so `services:` containers work on
    `localhost`.
  - Statically linked x86_64 Linux binaries (a `linux_amd64` actionlint or
    gitleaks download) run through Rosetta. Dynamically linked ones, and
    amd64-only images, need arm64 or multi-arch builds.
  - boonty-io/ci-runners' `host/smoke.sh` checks both on the host: a service
    on `localhost` inside a runner, and an amd64 actionlint.
  - Do not add the macmini arm to jobs that need KVM (the Android emulator):
    the VM has no nested virtualisation.
  - Setup lives in boonty-io/ci-runners.
- `runner=deskmini` (never the default) → the `deskmini` runner group:
  ephemeral x64 Linux runners on the office deskmini (labels `self-hosted`,
  `linux`, `x64`, `deskmini-linux`), four jobs at a time. The same rules as the
  Mac mini apply: a job lands there only when its `runs-on` carries the
  deskmini arm and the dispatch passes `runner=deskmini`; the group admits the
  internal repos it lists and never a public repo; nothing falls back to
  Blacksmith when the deskmini is down.
  - Both groups' settings, verified 2026-11-15 (`visibility: selected` means
    only the listed repos; the last two columns are workflow restriction and
    public repos):

    ```bash
    gh api orgs/boonty-io/actions/runner-groups \
      --jq '.runner_groups[] | select(.name=="macmini" or .name=="deskmini")
            | [.name, .visibility, .restricted_to_workflows, .allows_public_repositories] | @tsv'
    # macmini   selected  false  false
    # deskmini  selected  false  false
    ```
  - Each runner has its own Docker engine (Sysbox), so `services:` containers
    work on `localhost`. x64 binaries and amd64 images run natively.
  - Each runner container is capped at 3.5 GB and 2 CPUs, like the Mac mini's:
    a job that runs several heavy processes side by side may need to run them
    one after another there.
  - Do not add the deskmini arm to jobs that need KVM (the Android emulator):
    the runners run inside a VM with no nested virtualisation.
  - Setup lives in boonty-io/ci-runners (`host/linux/`).

## Making it enforceable

Each repository's ruleset file (`rulesets/repos/<repo>.json`,
`docs/rulesets.md`) lists the contexts its branches require: the suite
contexts (`ci/tests`, `ci/build`, `ci/verify`) where the repository runs them,
and `gates/verified` where it has moved to merge by GitHub
(`docs/merge-by-github.md`). A branch with a merge queue
(`docs/merge-queue.md`) does not require an up-to-date branch: the queue runs
every required suite again on its own commit. A context the file pins to the
GitHub Actions App (`"integration_id": 15368`) counts only when a workflow
posts it, so a PAT holding `repo:status` cannot satisfy it. A context listed
without an `integration_id` accepts a status from any source; the file is
what to read for which is which. Draft PRs are unmergeable already. `gh pr ready` is
refused by the ai-config PreToolUse hook until every required context is
green on HEAD.
