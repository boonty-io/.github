#!/usr/bin/env bash
# pin-bump-plan.sh: what pin-bump.yml does with a consumer's stable bump branch
# (chore/bump-boonty-github), ported from ai-config's bump-branch-plan.sh
# without the legacy-PR handling (this workflow never had per-version branches).
#
# Facts as JSON on stdin:
#   branch_exists    the stable branch is on the consumer
#   foreign_commits  commits on base..branch not made by the App: author not
#                    the App, or committer neither the App nor GitHub (a
#                    rebase from the GitHub UI keeps the author and commits as
#                    GitHub, so it is the App's; a human's amend is not)
#   open_pr          the open PR whose head is the stable branch, or null
#   same_tree        the new commit has the branch head's tree and parent
#   current          optional, default false: pin-bump.sh found the base
#                    already at the target (exit 3), so there is no bump
# Prints {action, reason}: create | update | unchanged | leave, or for a
# current consumer: close (an open bump PR the base has overtaken, all of
# whose commits are the App's) | leave (one carrying foreign commits) |
# current (no open bump PR).
# Exit 1 on facts it cannot read.
#
# pin-bump-plan.sh foreign <bot-email>: counts foreign_commits from
# `git log --format='%ae %ce'` lines on stdin (author, committer). A commit is
# the App's when its author is <bot-email> and its committer is <bot-email> or
# GitHub (noreply@github.com). Tested by test/pin-bump.test.sh.
set -uo pipefail
if [ "${1:-}" = foreign ]; then
  [ -n "${2:-}" ] || { echo "usage: pin-bump-plan.sh foreign <bot-email>" >&2; exit 2; }
  awk -v b="$2" 'NF && !($1 == b && ($2 == b || $2 == "noreply@github.com")) { n++ } END { print n + 0 }'
  exit
fi
facts="$(cat)"
jq -e '(.branch_exists|type=="boolean") and (.same_tree|type=="boolean")
  and (.foreign_commits|type=="number" and .>=0 and .==floor)
  and (.open_pr==null or (.open_pr|type=="number"))
  and ((.current // false)|type=="boolean")' >/dev/null 2>&1 <<<"$facts" \
  || { echo "pin-bump-plan.sh: the facts are not valid: $facts" >&2; exit 1; }
jq -c 'if (.current // false) then
    (if .open_pr == null then {action:"current", reason:"the base already pins the target; no bump PR is open"}
     elif .foreign_commits > 0 then {action:"leave", reason:"the base already pins the target, but PR #\(.open_pr) carries \(.foreign_commits) commit(s) not made by the App: left open"}
     else {action:"close", reason:"the base already pins the target: PR #\(.open_pr) is overtaken"} end)
  elif .foreign_commits > 0 then {action:"leave", reason:"the stable branch carries \(.foreign_commits) commit(s) not made by the App: left untouched"}
  elif .branch_exists | not then {action:"create", reason:"no stable branch yet: push it and open the PR"}
  elif .same_tree and .open_pr != null then {action:"unchanged", reason:"PR #\(.open_pr) already holds this bump"}
  else {action:"update", reason:"force-push the bump onto the stable branch"} end' <<<"$facts"
