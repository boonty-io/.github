# Rulesets as code

Each repository's own rulesets are described in `rulesets/repos/<repo>.json`.
A merge to `main` applies them, except `.github`'s own, which an owner
applies by hand (see ".github's own rulesets" below). Nobody edits a ruleset in the GitHub UI or with
a personal `gh api -X PUT` any more.

## How a change goes

1. Edit `rulesets/repos/<repo>.json`. To start a new repository's file:
   `scripts/rulesets.sh export boonty-io/<repo> > rulesets/repos/<repo>.json`.
2. Open a PR. The `rulesets` workflow runs `plan` and writes the diff against
   the live rulesets in its job summary. The plan fails if the PR's head has
   no `rulesets/repos` or no `rulesets/environments`: it never plans a PR
   against `main`'s files instead. Rebase a branch older than either
   directory. A file name (the repository) or an environment name outside
   `[A-Za-z0-9._-]`, or one that is `.` or `..`, is refused before any call.
3. Merge. Once a reviewer of the `rulesets` environment (Othella or
   HugoSudefou) approves the run, the workflow runs `apply`: rulesets named in
   the file are created or updated to match, except `.github`'s own, which
   are held for an owner. A live ruleset that no file names
   is reported `unmanaged` and left alone. Nothing is ever deleted.
4. Every day at 05:23 UTC, `plan` runs again. The run turns red when a live
   ruleset no longer matches its file (someone edited it by hand). Fix the
   file, or re-apply with `workflow_dispatch` in `apply` mode. For
   `.github` itself that run holds the change, so an owner re-applies it by
   hand with `RULESETS_APPLY_SELF=1` (".github's own rulesets" below).

A branch's merge queue is a `merge_queue` rule in the same file, with
`strict_required_status_checks_policy: false` beside it
(`docs/merge-queue.md`). It is applied and compared like any other rule.

Organization rulesets and classic branch protection are outside this
mechanism. To move a branch from classic protection to a ruleset, apply the
ruleset first and check it is live
(`gh api repos/<owner>/<repo>/rules/branches/<branch>`), then have an admin
remove the classic protection
(`gh api -X DELETE repos/<owner>/<repo>/branches/<branch>/protection`). Until
the removal, a strict classic setting still applies next to the merge queue.
Removing it before the apply leaves the branch unprotected in between.
`pos-app-android` `develop` and `main` have moved to
`rulesets/repos/pos-app-android.json`.

`scripts/rulesets.sh` is tested by `test/rulesets.test.sh` against a stub
`gh`. A failed read of a repository's rulesets stops the run before any write
to that repository, so a GitHub error can never look like "no rulesets" and
trigger a re-create. Repositories earlier in the run may already have been
applied; re-running converges, since an unchanged ruleset is left alone.

## `gates/verified` and epic branches

`gates/verified` is required on a repository's integration branch
(`staging`, or `develop` in `pos-app-android`), pinned to integration 15368.
Repositories with no active `staging` (pos-android-e2e_autotests, and
ai-config, whose `staging` is dormant) also require it on `main`. It is never required on a `main` fed by a delivery PR,
so delivery and release PRs are not blocked. `test/rulesets-files.test.sh`
checks the pin on every `rulesets/repos/*.json`, and, only in repositories
whose staging or develop ruleset requires it, that no ruleset naming
`refs/heads/main` requires it (`~DEFAULT_BRANCH` includes are not checked).

An epic branch, a `feat/*` branch other PRs merge into, gets its own ruleset
that names its exact ref (`refs/heads/feat/<epic>`), added when the epic opens
and removed when it lands. Not a `refs/heads/feat/*` pattern: ruleset
conditions match ref names only, and that pattern would also cover every
feature branch a PR merges from. A PR base of `main` is never in such a
ruleset, so delivery and release PRs into `main` are untouched.

## The spike sandbox

`boonty-io/spikes` holds the spike branches of the spike lane (ai-config `shared/59-spike-lane.md`). Its file, `rulesets/repos/spikes.json`, only keeps `main` from deletion and force pushes. Spike branches are pushed directly and never merged, so nothing else applies there.

Every other managed repository carries `no-spike-branches`: a `creation` rule with **no bypass actor**, so nobody can create a `spike/**` branch, org admins included. A repository that `spike start` accepts also refuses `<repo>/**`, the name a spike branch has (`api-core/<topic>` in api-core). The non-targets (ai-config, the superprojects, docs) keep `spike/**` only; docs uses `docs/...` branch names. A ruleset change or deletion can still lift the rule, and it goes through this repository's reviewed apply. `test/rulesets-files.test.sh` pins both shapes.

The plan and apply Apps must be installed on `boonty-io/spikes`. A failed read of any repository stops the whole run.

## No `claude/*` branches

Cloud Claude sessions (claude.ai project threads and claude.ai/code) push a harness branch named `claude/<slug>`, while ai-config `shared/41` wants `<type>/<topic>`. Those sessions load no repository hook, so the rule is enforced here: every managed repository but `spikes`, `.github` included, carries `no-claude-branches`, a `creation` rule on `refs/heads/claude/**` with **no bypass actor**. Only new refs are refused: an existing `claude/*` branch can still be pushed to and merged from. A session renames its branch to `<type>/<topic>` before its first push. `test/rulesets-files.test.sh` pins the shape.

## Environment protection

`rulesets/environments/.github.json` describes the two deployment environments
of this repository that hold the App keys: their reviewers, their deployment
branch policy (`main` only), `prevent_self_review` and `can_admins_bypass`.
Every plan (PR, daily, dispatch) compares it with the live environments
(`scripts/environments.sh plan`, tested in `test/rulesets.test.sh`) and exits
2 on drift: a notice on a PR, a red run on the schedule.

Nothing applies this file, `apply` included. These environments guard the
keys `apply` itself uses, so a change to them is made by an owner in
Settings → Environments, and the file is updated in the same PR. The
comparison only proves the two still agree.

| Environment     | Used by                          | App, permission                              | Reviewers               | Branches |
| --------------- | -------------------------------- | -------------------------------------------- | ----------------------- | -------- |
| `rulesets-plan` | every plan: PR, schedule, dispatch `plan` | `boonty-rulesets-read`, Administration: read | none                    | `main`   |
| `rulesets`      | apply only: push to `main`, dispatch `apply` | `boonty-rulesets`, Administration: read and write | Othella, HugoSudefou | `main`   |

A plan never waits for a reviewer, and the write key is used only by an
apply a reviewer approved. Reading an environment needs only read access to
this repository, which is public, so the read App needs no permission beyond
Administration: read and Metadata: read. `can_admins_bypass` is `true` on both, as live
today: a repository admin can still deploy to `rulesets` without a review.

### Bypass actors: the tradeoff

GitHub shows a ruleset's bypass actors only to a token that can write it.
Every plan now runs with the read-only App, so every plan leaves bypass
actors out of the comparison (`RULESETS_SKIP_BYPASS=1`) and says so. Before
this split the daily plan used the write key and caught a bypass actor edited
by hand. That check is given up, so that the write key never runs
unreviewed. An apply still compares bypass actors and re-asserts them for
every ruleset it updates: to check them, dispatch the workflow in `apply`
mode and have a reviewer approve it. A bypass actor that drifted on a ruleset
whose other fields match stays undetected until such an apply.

## One-time setup (an org owner)

1. Create a GitHub App owned by `boonty-io`, for example `boonty-rulesets`:
   - Repository permissions: **Administration: Read and write**,
     **Metadata: Read-only**. Nothing else.
   - No webhook, and installable only on this account.
2. Create a second App, `boonty-rulesets-read`: the same, but
   **Administration: Read-only**. It is the only key a plan can reach.
3. Install both on **All repositories** of `boonty-io`.
4. In `boonty-io/.github` → Settings → Environments, create `rulesets`:
   - Secrets `RULESETS_APP_ID` (the write App's ID) and
     `RULESETS_APP_PRIVATE_KEY` (a private key generated for it).
   - **Required reviewers**: Othella and HugoSudefou.
   - **Deployment branches and tags**: *Selected branches*, `main` only.
5. Create `rulesets-plan`:
   - Secrets `RULESETS_PLAN_APP_ID` and `RULESETS_PLAN_APP_PRIVATE_KEY`, for
     the read App.
   - No reviewer.
   - **Deployment branches and tags**: *Selected branches*, `main` only.

   Do this before merging a workflow that names `rulesets-plan`: GitHub
   creates a missing environment on first use, with no secrets and no
   branch policy, and every plan then fails.

   PR plans still run with `main` as their ref: they run on `workflow_run`
   when the PR's `ci` run completes, which runs `main`'s workflow and scripts
   and takes only the PR's `rulesets/repos/*.json` and
   `rulesets/environments/*.json` as data. A workflow edited on a branch
   cannot reach either key. Not `pull_request_target`: GitHub's default
   Actions policy blocks it in public repositories (enforced from 2026-12-02),
   and this repository is public. Every same-repo PR is planned (no path
   filter), and the result shows on the PR as commit status `rulesets/plan`,
   linking to the run, not as a check: a `workflow_run` run is listed under
   `main`. A `workflow_run` workflow only runs from `main`, so a change to
   this path is first exercised after it merges.
6. Run the `rulesets` workflow by hand in `plan` mode. It must report every
   ruleset and both environments `unchanged`.

The write App's token can change any ruleset in the org. Its key lives only
in the `rulesets` environment of this repository, which only `main` can use,
behind a required reviewer, and `main` is itself protected
(`rulesets/repos/.github.json`: PR with no required approval, required
checks, admin bypass only through a PR). `plan` never writes, whatever its
token.

## .github's own rulesets

`apply` does not write `.github`'s own rulesets unless an owner sets
`RULESETS_APPLY_SELF=1`, so the App does not loosen, unattended, the
protection of the repository that holds its key. `plan` and the daily drift
check still compare `rulesets/repos/.github.json` with the live state. When a
merged change to that file reaches `apply`, the run reports it as `held`,
applies every other repository, and fails with exit 3. An owner then applies
it from a checkout of `main`, with their own token:

```bash
RULESETS_APPLY_SELF=1 scripts/rulesets.sh apply boonty-io rulesets/repos/.github.json
```

`RULESETS_APPLY_SELF` takes `1`; `0` or empty means held, and any other value
stops `plan` and `apply` before any call. No workflow sets it
(`test/rulesets-workflow-files.test.sh` scans `.github/workflows`). The
repository name is matched case-insensitively, as GitHub resolves it, so
`.GitHub.json` is held too.

This is a speed bump, not a lock:

- `main` needs no approval, so a PR could also edit the script or the
  workflow. The reviewer who approves the apply run is still the last
  checkpoint, and a change that lifts this hold is in the diff that reviewer
  sees. The test that checks no workflow sets `RULESETS_APPLY_SELF` can be
  edited in the same PR, so it catches drift, not intent.
- The hold matches the file's basename. Any other spelling that GitHub would
  still resolve to `.github` (an old name after a rename, for one) is not
  held. Review any new file under `rulesets/repos/`.
- While a held change waits for the owner, every apply fails red with exit 3,
  even when its own repositories applied cleanly. Read the run's annotation
  before approving the next one, and apply the held change promptly.

## Code-owner review on ai-config

ai-config's `Main` ruleset sets `require_code_owner_review` (ai-config#1921). Its `.github/CODEOWNERS` owns the code Claude sessions run and the files that decide what runs: `hooks/`, `scripts/`, `agents/`, `skills/`, `plugins/`, `commands/`, `manifests/`, `actions/`, `.claude/`, `.claude-plugin/`, `.husky/`, `.npmrc`, `.github/scripts/`, the plugin and skill locks and the CODEOWNERS file. A PR touching one of them needs an owner's approval; docs, fragments and learnings PRs need none, as before. `package.json`, the lockfile, `.github/workflows/`, `.github/actions/` and `.github/dependabot.yml` stay unowned because Dependabot edits the first four every week: a change there, including one to the auto-merge and gating workflows, still lands without a code owner. On 2026-12-11 no release or bump workflow wrote an owned path (checked with `git grep -n "git push\|contents:" .github/workflows/release.yml .github/workflows/plugin-pin.yml` in ai-config, and `gh pr view <n> --json files` on the `app/boonty-automation` PRs among its last 60 merges); a new workflow that does will wait on an owner.

The bypass actors of `Main` (organization and enterprise owners, the admin role, in `pull_request` mode) can still merge past the requirement. For them this is detection, not prevention: GitHub records the bypass on the PR, and nothing alerts on it. `test/rulesets-files.test.sh` pins the setting; it does not prove the rule binds. After the apply, a throwaway PR touching `hooks/` must show its merge blocked until an owner approves.

## Requiring gates/verified needs the caller first

`gates/verified` is posted only by a repository's
`.github/workflows/gates-verify.yml` caller, and `pull_request_target` runs
the copy on the default branch (`docs/merge-by-github.md`). A ruleset that
requires the context on a repository without that copy makes every PR there
wait forever. So, before any ruleset read or write, `plan` and `apply` check
every file with an `active` ruleset whose `required_status_checks` include
`gates/verified`. Each such file costs one read of that one path, with no
`ref`, which means the default branch. The script prints no file body.

- A 404 means the file was not found. The run names each such repository,
  reads and writes no ruleset, and exits 4 once every file is checked. A 404
  can also mean the repository is not reachable by the token, for example
  after a rename. The message says so.
- Any other failure, a 403 included, is a read error and exits 1 at once,
  even after a 404 was named.
- `evaluate` and `disabled` rulesets block nothing, so they are not checked.

To roll the requirement out to a repository, merge the caller to its default
branch first, then the ruleset change. For a repository whose integration
branch is not its default branch (docs: `staging` against `main`), that means
after the next delivery to the default branch.

Exit 4 is fail-closed and covers the whole run, not just one repository. One
repository with a missing caller stops `apply` for all of them, and turns
every PR plan and the daily drift check red, even for unrelated changes. Exit
4 also takes precedence over a held `.github` change (exit 3), because
nothing is written at all. There are two ways out:

- A `.github` PR that removes the requirement from that file. Its own plan
  runs `main`'s script against the PR's files, so it passes once the
  requirement is gone.
- A PR in the target repository that adds the caller back. It triggers no
  rulesets plan, so the check turns green at the next plan run: the daily
  schedule, a dispatch, or the next `.github` PR.

A `.github` PR that adds a requirement is checked by its own plan, since
`main`'s script reads the PR's files. A change to this script is first
exercised by the plans after it merges.

Known limit: the check is conservative for queue entries. On a merge-queue
entry, `merge_group` runs the caller from the queue commit, not from the
default branch. A requirement that only a merge queue would exercise still
asks for the default-branch caller.

Both tokens, plan and apply, are minted with `permission-contents: read` for
this check. The GitHub Apps `boonty-rulesets-read` and `boonty-rulesets`
must grant Contents: read. Without it, minting the token fails and the
workflow stops before running anything.
