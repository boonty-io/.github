# Bot review check (`bot-review-check.yml`)

The rule is ai-config `shared/43-gitflow.md`, "Bot review threads before merge". Wait for the bot review of the head, answer every thread, and only then enqueue. This check backs that rule on a merge-queue branch.

It exists because the ruleset's `required_review_thread_resolution` is judged when the PR enters the queue. On 2026-12-02, boonty-io/ai-config#1770 was enqueued at 14:58:26. Graphify posted three review threads at 15:02:25, and the PR landed at 15:03:23 with all three unresolved.

## What fails

[`scripts/bot-review-check.sh`](../scripts/bot-review-check.sh) fails the merge-queue entry when any of these holds:

- the PR has an unresolved review thread, from anyone;
- a `Graphify` check run (app `graphify-labs`) on the PR head is not `completed`;
- there is no `Graphify` check run on the head, and less than 10 minutes have passed since the later of two times: when the PR became ready, and when its head commit was made. "Ready" is the PR's last `ready_for_review` event, or its creation when it was never a draft. The head commit counts because Graphify reviews each new head.

After 10 minutes, a missing Graphify run passes with a notice. A workspace past Graphify's monthly review cap gets no review, and the check must not hold every PR until the cap resets. A read that fails, or a PR with more than 100 review threads, fails the check. Such a PR never passes, so an owner merges it through the ruleset bypass.

The check narrows the gap and does not close it. It judges once, when the queue builds the entry. A thread posted after that is not seen, whether Graphify posts it after its run or another bot does.

A failure dequeues the entry. Answer the threads (fix with a regression test, or reply with evidence and resolve), or wait for the review, then enqueue again. This is not a flaky queue check, so re-enqueueing after acting on it is not a flake re-run.

On `pull_request` the workflow passes with a notice, so the context reports on the PR too. A PR-time run would read the threads before the bot posts them, and resolving a thread does not re-run it.

## Wiring

Copy [`templates/bot-review-check.yml`](../templates/bot-review-check.yml) into the repo's `.github/workflows/` and pin the `uses:` commit. Then make `bot-review-check` a required context in the repo's `rulesets/repos/<repo>.json`. Do that only after the caller is on the base, or the queue waits on a context that never reports. `runs_on` picks the runner, as in `coauthor-check.yml`.

## Why it can be trusted

The token reads only: `pull-requests`, `checks`, and `contents` for the script. No secret is passed. The scripts come from this repository at the workflow's own commit, never from the caller's checkout.

Tests: `test/bot-review-check.test.sh` replaces `gh` with a stub. It covers resolved and unresolved threads, a Graphify run still queued or running, and the 10-minute window from the last ready event or from creation. It also covers a head committed after the PR became ready, a same-named run from another app, a thread list over one page, failed reads and a bad PR number.
