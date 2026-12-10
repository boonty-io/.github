#!/usr/bin/env bash
# base-guard.sh — fail a pull request into main unless its head is the repo's delivery
# branch, hotfix/<name>, or dependabot/<name> opened by dependabot[bot], and a branch of
# this repository.
#
# Run by .github/workflows/base-guard.yml. Every input is an environment variable:
#   EVENT             pull_request | merge_group
#   REPO              owner/name of this repository
#   DELIVERY_BRANCH   the branch that feeds main (staging; develop for pos-app-android)
#   pull_request:  BASE_REF, HEAD_REF, HEAD_REPO (the PR's base, head ref, head repo),
#                  PR_AUTHOR (the login that opened the PR: pull_request.user.login)
#   merge_group:   MG_HEAD_REF, MG_BASE_REF (the queue entry's refs). The entry's PR
#                  comes from merge-group-target.sh beside this file, and its head from
#                  `gh api repos/<REPO>/pulls/<n>` (read-only token in GH_TOKEN), with its
#                  author; PR_AUTHOR from the environment is never read there.
#
# Exit 0: allowed, or the base is not main (a notice). Exit 1: refused with an ::error::
# that says why (and, for a disallowed branch, names it and what is allowed), or an input
# that cannot be read.
# Tested by test/base-guard.test.sh.
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

refuse() { echo "::error::base-guard: $1"; exit 1; }

PROTECTED_BRANCH=main
: "${REPO:=}" "${DELIVERY_BRANCH:=}"
[ -n "$REPO" ] && [ -n "$DELIVERY_BRANCH" ] || refuse "REPO and DELIVERY_BRANCH are required"

case "${EVENT:-}" in
pull_request)
  base="${BASE_REF:-}" head="${HEAD_REF:-}" head_repo="${HEAD_REPO:-}" author="${PR_AUTHOR:-}"
  ;;
merge_group)
  target="$("$here/merge-group-target.sh" "${MG_HEAD_REF:-}" "${MG_BASE_REF:-}")" ||
    refuse "the merge-queue ref is not gh-readonly-queue/<base>/pr-<n>-<sha> on the event's base"
  pr="$(sed -n 's/^pr=//p' <<<"$target")"
  base="$(sed -n 's/^base=//p' <<<"$target")"
  if [ "$base" != "$PROTECTED_BRANCH" ]; then
    echo "::notice::base-guard: the queue merges into $base, not $PROTECTED_BRANCH: nothing to guard"
    exit 0
  fi
  # One field per line: a tab is whitespace to `read`, so an empty field would shift the
  # next one into it; a branch name cannot hold a newline.
  pr_head="$(gh api "repos/$REPO/pulls/$pr" --jq '.head.ref, (.head.repo.full_name // ""), (.user.login // "")')" ||
    refuse "could not read pull request #$pr of $REPO"
  { IFS= read -r head; IFS= read -r head_repo; IFS= read -r author; } <<<"$pr_head"
  ;;
*) refuse "unsupported event '${EVENT:-}' (pull_request or merge_group)" ;;
esac

[ -n "$base" ] || refuse "the pull request's base is empty"
if [ "$base" != "$PROTECTED_BRANCH" ]; then
  echo "::notice::base-guard: base is $base, not $PROTECTED_BRANCH: nothing to guard"
  exit 0
fi
# Branch names cannot hold newlines or ':', so this also keeps the head out of any
# workflow command when it is printed below.
[[ "${head:-}" =~ ^[A-Za-z0-9._/-]+$ ]] || refuse "the head ref is empty or has characters a branch here never has"
# GitHub repository names are case-insensitive.
[ "$(tr '[:upper:]' '[:lower:]' <<<"${head_repo:-}")" = "$(tr '[:upper:]' '[:lower:]' <<<"$REPO")" ] ||
  refuse "the head is a branch of '${head_repo:-unknown}', not of $REPO; a pull request into $PROTECTED_BRANCH comes from this repository"

case "$head" in
"$DELIVERY_BRANCH" | hotfix/?*)
  echo "base-guard: $head into $PROTECTED_BRANCH is allowed"
  exit 0
  ;;
dependabot/?*)
  # Dependabot security updates ignore target-branch and always open against the default
  # branch. Only GitHub's own login passes: a user login cannot hold [ or ], so no person
  # can present dependabot[bot]. A branch merely named dependabot/* is refused below.
  if [ "${author:-}" = 'dependabot[bot]' ]; then
    echo "::warning::base-guard: $head is Dependabot's own PR into $PROTECTED_BRANCH; bring the same bump onto $DELIVERY_BRANCH too"
    exit 0
  fi
  ;;
esac
refuse "a pull request into $PROTECTED_BRANCH comes from $DELIVERY_BRANCH, hotfix/<name> or Dependabot's own dependabot/<name>; this one comes from $head. Retarget it to $DELIVERY_BRANCH."
