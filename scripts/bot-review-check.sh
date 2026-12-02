#!/usr/bin/env bash
# bot-review-check.sh <owner/repo> <pr-number>
#
# Fails a merge-queue entry whose pull request still owes an answer to a bot
# review (ai-config shared/43, "Bot review threads before merge"). It fails
# when any of these holds:
#   1. the PR has an unresolved review thread, from anyone;
#   2. a Graphify check run (app graphify-labs) on the PR head is not completed;
#   3. there is no Graphify check run on the head, and the later of the PR
#      becoming ready (its last ready_for_review event, else its creation) and
#      the head commit's date is less than BOT_REVIEW_WAIT seconds ago
#      (default 600): Graphify reviews each new head. After that, a missing
#      run passes: a workspace past Graphify's monthly review cap gets no review.
#
# It narrows the gap and does not close it: it judges once, when the entry is
# built, so a thread posted after that (by Graphify after its run, or by
# another bot) is not seen. A PR with more than 100 review threads always
# fails; an owner merges it by the ruleset bypass.
#
# Why at the merge group: the ruleset's required_review_thread_resolution is
# judged when the PR enters the queue. ai-config#1770 entered at 14:58:26
# and landed at 15:03:23 with three Graphify threads posted at 15:02:25.
#
# Reads with `gh` (from PATH, authenticated by GH_TOKEN): one GraphQL read of
# the PR, one REST read of the head's check runs named Graphify. A read that
# fails, or more review threads than one page holds, fails the check: a check
# that could not look has not passed. BOT_REVIEW_NOW (epoch seconds) replaces
# the clock, for the tests only.
# Tested by test/bot-review-check.test.sh.
set -uo pipefail
repo="${1:-}" pr="${2:-}"
wait_s="${BOT_REVIEW_WAIT:-600}"
now="${BOT_REVIEW_NOW:-$(date -u +%s)}"

err() { echo "::error title=bot-review-check::$1"; exit 1; }
[[ "$repo" =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ ]] || err "'$repo' is not an owner/repo."
[[ "$pr" =~ ^[1-9][0-9]*$ ]] || err "'$pr' is not a PR number."
[[ "$wait_s" =~ ^[0-9]+$ && "$now" =~ ^[0-9]+$ ]] || err "BOT_REVIEW_WAIT and BOT_REVIEW_NOW must be integers."

# shellcheck disable=SC2016 # GraphQL variables, not shell ones
query='query($o:String!,$r:String!,$n:Int!){repository(owner:$o,name:$r){pullRequest(number:$n){
  headRefOid createdAt commits(last:1){nodes{commit{committedDate}}}
  timelineItems(itemTypes:[READY_FOR_REVIEW_EVENT],last:1){nodes{...on ReadyForReviewEvent{createdAt}}}
  reviewThreads(first:100){totalCount nodes{isResolved}}}}}'
pr_json="$(gh api graphql -f query="$query" -f o="${repo%/*}" -f r="${repo#*/}" -F n="$pr")" \
  || err "could not read #$pr."
facts="$(jq -er '.data.repository.pullRequest
  | [.headRefOid, (.timelineItems.nodes[-1].createdAt // .createdAt), .commits.nodes[-1].commit.committedDate,
     .reviewThreads.totalCount, ([.reviewThreads.nodes[] | select(.isResolved | not)] | length),
     (.reviewThreads.nodes | length)] | @tsv' <<< "$pr_json")" || err "could not parse the answer for #$pr."
IFS=$'\t' read -r head ready_at head_at total open seen <<< "$facts"
[[ "$head" =~ ^[0-9a-f]{40}$ ]] || err "could not read the head of #$pr."
[ "$total" = "$seen" ] || err "could not read every review thread of #$pr ($seen of $total)."
# The window starts at the later of ready and the head commit.
ready_s="$(jq -enr --arg a "$ready_at" --arg b "$head_at" '[$a, $b] | map(fromdateiso8601) | max')" \
  || err "could not read when #$pr became ready or when its head was committed."

runs="$(gh api "repos/$repo/commits/$head/check-runs?check_name=Graphify&per_page=100")" \
  || err "could not read the Graphify check runs on $head."
read -r n_runs n_pending < <(jq -er '[.check_runs[] | select(.app.slug == "graphify-labs")]
  | "\(length) \([.[] | select(.status != "completed")] | length)"' <<< "$runs") \
  || err "could not parse the Graphify check runs on $head."

bad=0
if [ "$open" -gt 0 ]; then
  echo "::error title=bot-review-check::#$pr has $open unresolved review thread(s). Fix each finding or reply with evidence, then resolve the thread (ai-config shared/43), and enqueue again."
  bad=1
fi
if [ "$n_pending" -gt 0 ]; then
  echo "::error title=bot-review-check::Graphify is still reviewing $head. Enqueue again once its check completes and its threads are answered."
  bad=1
elif [ "$n_runs" = 0 ] && [ $((now - ready_s)) -lt "$wait_s" ]; then
  echo "::error title=bot-review-check::no Graphify review yet: #$pr became ready, or got its head, $(( (now - ready_s) / 60 )) min ago, under $((wait_s / 60)) min. Enqueue again once the review is in, or after $((wait_s / 60)) min if none comes."
  bad=1
fi
[ "$bad" = 0 ] || exit 1
[ "$n_runs" = 0 ] && echo "::notice title=bot-review-check::no Graphify check run on $head after $((wait_s / 60)) min; passing without a bot review."
echo "#$pr at $head: no unresolved review thread, no Graphify review pending."
