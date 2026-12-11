# Claude security scan (`claude-security-scan.yml`)

The `security` gate reviews each diff, but nothing scans a whole repository for flaws that span files, such as an IDOR, an auth bypass, or an SSRF across modules. This workflow runs Anthropic's claude-security action ([`anthropics/claude-plugins-official/plugins/claude-security`](https://github.com/anthropics/claude-plugins-official/tree/main/plugins/claude-security), its `CI.md`) as a scheduled scan of the whole repository. The scan maps the code, hunts per component, and has each finding challenged by verifier agents. Its reports are evidence for the quarterly AI-assisted internal tests promised in the ISO 27001 work.

It does not run per pull request: a whole-repository scan can take hours and costs far more than a diff review.

## What it files

One issue per scan, in the scanned repository, with the `security` label when the repository has one:

- **`Security scan: N findings (C critical, H high, M medium, L low), <date>`** when the scan completed with findings.
- **`Security scan left no report, <date>`** when the scan failed, timed out or was cancelled, or wrote a verdict the workflow could not read. A scan that refuses a public repository, or that a newer run replaces while it waits in the queue, counts as failed or cancelled and files this too.
- Nothing when the scan completed with `verdict=pass` and zero findings.

The issue carries the counts and the run link, never a finding's text. The findings are in the run's **job summary**, which only people with access to the repository can read. Triage them there, and keep each finding's detail out of the issue, its comments, branch names, commits and PR text (ai-config `shared/43-gitflow.md`, security row): a fix PR says `Refs:` the issue.

[`scripts/claude-security-issue.sh`](../scripts/claude-security-issue.sh) makes the decision. Tests: `test/claude-security-issue.test.sh`.

## Owner steps before the first run

1. **A Claude API key, scoped and capped.** In the Claude Console, create a workspace used only for this scan, give it a monthly spend limit, and create a key in that workspace. Keys not scoped to a workspace fail the job with HTTP 400. Save the key as the repository secret `ANTHROPIC_API_KEY`. Workload identity federation keeps no secret in the repository and is the better long-term setup (CI.md, "Setup with workload identity federation"); this workflow takes the key for the pilot.
2. **Allowed actions.** If the organization allows only listed actions, allow `anthropics/claude-plugins-official/plugins/claude-security`, plus the actions it uses: `anthropics/claude-code-action`, `oven-sh/setup-bun` and `actions/upload-artifact`. Otherwise the first run fails with "action not allowed".
3. **Issues enabled** on the repository, or `gh issue create` fails and the scan's result goes unreported.

## Wiring

Copy [`templates/claude-security-scan.yml`](../templates/claude-security-scan.yml) into the repo's `.github/workflows/` and pin the `uses:` commit. Use it only in internal or private repositories, because the job summary discloses the findings (CI.md, "Getting started").

- The schedule runs quarterly, at 04:23 UTC on the first day of January, April, July and October. **Run workflow** starts a scan by hand.
- GitHub runs a schedule as whoever last edited its `cron` line. If that is an app, such as a bot that bumps pins, the scan refuses to start unless `allowed_bots` names it.
- `model` defaults to `opus`, which is several times cheaper than the action's default model for a whole-repository scan. `scan_effort` defaults to `medium`.
- The scan job times out at 360 minutes. A timed-out scan files "left no report".

## Why it can be trusted

- The action runs with `sudo` and changes the runner. So it runs in its own job with `contents: read` only, and it is pinned by full commit (CI.md, "Limits"). The repository checkout has `persist-credentials: false`.
- The scan runs in the action's sandbox, which has no network and no job token (CI.md, "Limits"). It can spend the model credential but does not hold it.
- The verdict file is data written by an agent run. The scan job exports only lines that match fixed patterns, and the script validates them again and never evaluates them.
- The scan job first refuses a repository that is not private or internal, since the job summary holds the findings.
- One scan runs per repository at a time (a `concurrency` group): a second **Run workflow** waits, rather than spending the key twice. Anyone with write access can still start a scan, so the workspace spend limit is what bounds the cost. A repeated run also files a second issue for the same quarter.
- The agent reads the repository's content with the API key available to the action. A prompt injected into the code can therefore spend the key, up to the workspace limit, or write a false clean verdict. It cannot reach the issue text or the shell.
- `issues: write` lives only in the second job, on a fresh runner. That job runs this repository's own script at the workflow's own commit, never the caller's code.

## Pilot

api-pos first, from a caller PR that pins this workflow's merged commit. After its first scan, record here the time it took, its cost (from the Console workspace's usage), and how many of its findings survived triage. Then schedule api-core, api-webapp, webapp-admin and pos-app-android, or change `scan_effort` or `model` first if the cost calls for it.
