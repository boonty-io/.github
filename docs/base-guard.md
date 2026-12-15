# Base guard (`base-guard.yml`)

Fails a pull request into `main` unless its head is the repository's delivery branch
(`staging`, or `develop` in pos-app-android) or `hotfix/<name>`, and is a branch of the same
repository. A PR into any other base passes with a notice, so one caller covers every PR.
Decision D5 of the spike lane (2026-12-09): spike or feature work reaches `main` only through
the delivery branch, its queue and its gates.

## Dependabot

Dependabot security updates ignore `target-branch` and always open against the default branch.
A `dependabot/<name>` head into `main` therefore passes, with a warning to bring the same bump
onto the delivery branch, **only when the PR's author is `dependabot[bot]`** (decision,
2026-12-10). The author is `pull_request.user.login` on `pull_request`, and the pulls API's
`.user.login` on `merge_group`; it is never `github.actor`, and the queue path never reads it
from the environment. A user login cannot contain `[` or `]`, so no person can present it. A
branch merely named `dependabot/*` is refused like any feature branch. This mirrors
webapp-admin's `scripts/branch-policy-check.sh`.

Residual risk: a person with push access can add commits to Dependabot's branch, and the PR's
author stays the bot. The repository's required checks and review are the control there.

## Adding it to a repository

Copy [`templates/base-guard.yml`](../templates/base-guard.yml) into the repo's
`.github/workflows/`, pin the `uses:` commit, and set `delivery_branch`. `runs_on` picks the
runner as a JSON string or array (default `'"ubuntu-latest"'`, or `'["self-hosted","deskmini"]'`),
as in `coauthor-check.yml`. The caller must grant
`contents: read` and `pull-requests: read`: a reusable workflow's token can never exceed its
caller's, and the `merge_group` run reads the queued PR from the API.

It runs on `pull_request` `opened`, `edited`, `synchronize` and `reopened` (`edited` re-checks a
PR retargeted to `main`) and on `merge_group` `checks_requested`. On `merge_group` the queue
ref (`gh-readonly-queue/main/pr-<n>-<sha>`, read by `scripts/merge-group-target.sh`) names the
one PR the entry adds; the guard reads that PR's head.

A called workflow reports as `<caller job> / <called job>`, so the template's caller reports
`base-guard / base-guard` (as `coauthor / coauthor-check` and `docs-impact / check` do). Make
that a required context in `rulesets/repos/<repo>.json` only after the caller is on `main`, or
the queue waits on a context that never reports.

Required on `main` (boonty-io/.github#99), pinned to integration 15368: api-core, api-webapp,
webapp-admin, webapp-business, webapp-core. On 2026-12-15 each `main` had the caller, pinned to
a .github commit that includes the Dependabot lane (#83), and its last release PR got a
`base-guard` success on `pull_request` and `merge_group`. `test/rulesets-files.test.sh` pins
that exact list, so adding a repo means checking both on its `main` first. Waiting:
api-pos (its `main` pins 5935284, before #83; joins after its next staging→main release) and
pos-app-android (no caller on `main` yet; joins after its next develop→main release).

## Callers

| Repo | `delivery_branch` | Notes |
| --- | --- | --- |
| api-core | staging | |
| api-pos | staging | |
| api-webapp | staging | |
| webapp-admin | staging | Dependabot PRs targeted main in the 90-day survey |
| webapp-business | staging | |
| webapp-core | staging | |
| pos-app-android | develop | |

Not callers: repos whose integration branch is `main` (ai-config, pos-android-e2e_autotests,
.github, crm). The superprojects (boonty-admin, boonty-business, boonty-pos) and docs take
direct PRs into `main` by design (hand-pinned releases, docs work); guarding them waits on a
decision about those heads.

## What it does not stop

A `pull_request` run uses the PR's own copy of the caller workflow, so a PR can edit or delete
it and still report a green `base-guard`. The guard stops mistakes, not a determined author. A
ruleset "required workflows" rule, which runs the workflow from the default branch, is the
enforcing follow-up. Admins can bypass rulesets.

## Tests

`test/base-guard.test.sh` runs `scripts/base-guard.sh` with a stub `gh` over both events: the
delivery branch, `hotfix/<name>`, Dependabot's own PRs and branches only named like them (wrong,
empty, case-different or suffixed author, a fork, an author in the environment on the queue
path), other heads, forks, case-different repo names, a deleted head
repo, unreadable PRs, malformed queue refs, other bases, and heads with characters a branch
never has. Static cases check the workflow and template triggers and permissions.
