#!/usr/bin/env bash
# Decide the `gates/verified` commit status of a pull request head.
#
#   gates-verify.sh <comments.json> <writers.txt> <base-branch> <content-sha256> [<facts.json>] [<docs-only>] [<bump-reproduces>]
#
# <comments.json>   the PR's issue comments as the REST API returns them.
# <writers.txt>     logins (one per line) whose permission on the repository
#                   is write, maintain or admin; the caller asks the API.
# <base-branch>     the PR's current base branch name.
# <content-sha256>  sha256 of the pinned diff merge-base(base, head)..head, as
#                   computed by scripts/gate-content-hash.sh (the same command
#                   `boonty-ai gate publish` runs).
# <facts.json>      optional, written by the workflow from the API:
#                   {"repo","title","cross_repo","changed_files",
#                    "files":[{"filename","previous_filename"?}]}.
#                   Read only when there is no writer's receipt (see below).
#                   Empty or absent: no exemption.
# <docs-only>       optional, `true` only when scripts/lean-diff-ok.sh measured
#                   merge-base..head as docs-only; anything else is false. Read
#                   only for a lean receipt.
# <bump-reproduces> optional, `true` only when the bump job reproduced the PR:
#                   scripts/bump-reproduces.sh exited 0 for the version the
#                   title names (exempt_bump), or scripts/pin-bump-reproduces.sh
#                   for the sha it names (exempt_pin_bump). Read only with no
#                   writer's receipt, for a PR one of those rules matches.
#
# Prints two lines for $GITHUB_OUTPUT:
#
#   state=success|failure|pending
#   description=<one line, at most 140 characters>
#
# The receipt is the most recently written (updated_at) comment whose body
# STARTS with the plain-text `boonty-gates/v1` marker (not an HTML comment:
# some write paths escape `<`) and whose author is in <writers.txt>. Its fenced
# json block is
#   {"v":1,"sha":…,"base":…,"content_sha256":…,"gates":{<gate>:"pass"|…}}
# posted by `boonty-ai gate publish` once the four Phase 5 gates pass.
#
# success  every gate in GATES is "pass", the receipt's base is the PR's base,
#          and content_sha256 equals <content-sha256>. The head sha is not
#          compared: a rebase onto a base that touched none of the diff's files
#          leaves the pinned diff, full blob ids included, byte-identical. Any
#          change to a diffed file, whitespace included, changes the hash.
# failure  a gate is missing or not "pass", the base or the content changed
#          since the gates ran, the receipt is unreadable, or the hash is empty.
# pending  no receipt yet.
#
# A receipt with "roster":"lean" (ai-config `gate publish` for a docs-only
# roster) is never judged as the four gates: `success` only when its gates are
# exactly {"code-review":"pass"}, its base and content_sha256 match as above,
# and <docs-only> is `true`. Any roster other than "lean" or "full" (absent
# means "full") is a failure.
#
# Exemption, only when no writer's receipt exists (a receipt, passing or not,
# is always judged as above): `success` for an ai-config learnings PR, which
# merges without the four gates by rule (ai-config shared/45, shared/48):
# base main, head in this repository, title `docs(shared-learnings): …`, a
# complete file list (its length is GitHub's changed_files: pulls/files stops
# at 3000), and every path and every renamed-from path one file directly
# under shared-learnings/ ending .md, with no newline. Also `success` for a
# crm release PR opened by the boonty-automation App (exempt_release below;
# docs/merge-by-github.md). There is no delivery
# exemption: gates/verified is required on integration branches only, never
# on a main fed by a staging→main PR (docs/merge-by-github.md).
set -euo pipefail
comments="${1:?comments.json}"; writers="${2:?writers.txt}"; base="${3-}"; content="${4-}"; facts="${5-}"; docs_only="${6-}"; bump_ok="${7-}"
GATES="architecture-reviewer code-review security claim-verifier"
MARKER='boonty-gates/v1'

# The rule table: one named jq predicate per class of PR that does not carry
# the four gates. Each is read as `<input> | <name>` and must be true; an
# error, a missing field or a wrong type makes it false (jq -e, errors to
# /dev/null). A new class adds one definition here and one call below.
RULES='
  # ai-config learnings PR, on the facts (no receipt needed). Only `.files`
  # needs a type check: an object of valid entries would iterate like the
  # array. Paths: one .md directly under shared-learnings/, no newline.
  def path_ok: test("\\Ashared-learnings/[^/\n]+\\.md\\z");
  def exempt_learnings($base):
    .repo == "boonty-io/ai-config"
    and $base == "main"
    and .cross_repo == false
    and (.title | test("\\Adocs\\(shared-learnings\\): .+"))
    and (.files | type) == "array"
    and (.files | length) > 0
    and (.files | length) == .changed_files
    and all(.files[];
          (.filename | path_ok)
          and (.previous_filename == null or (.previous_filename | path_ok)));
  # lean receipt (ai-config shared/45, docs-only), on the receipt: code-review
  # and nothing else, passing. The docs-only part is the server measure
  # (scripts/lean-diff-ok.sh), never the receipt.
  def lean_gates_ok: .gates == {"code-review": "pass"};
  # ai-config bump PR, on the facts (no receipt needed): the dispatch title and
  # branch name one version (or the branch is the stable
  # chore/bump-ai-config-latest, updated in place, which names none: the title
  # alone does), the head is not a fork, and the repo is a consumer. The
  # content is never trusted from the facts: the PR passes only
  # when scripts/bump-reproduces.sh reproduced it (<bump-reproduces> = true).
  def bump_version:
    (.title | capture("\\Achore\\(deps\\): bump @boonty-io/ai-config to v(?<v>[0-9]+\\.[0-9]+\\.[0-9]+)\\z").v);
  # The version is bound first, outside the `and` chain, so the rule does not
  # depend on how a jq version parses `A and B as $v | C`. With that form the
  # valid bump.json fixture returned pending on the CI runner (cause not
  # isolated: jq errors go to /dev/null here) and passed on macOS jq 1.7.1.
  # No apostrophe in this block: it is one single-quoted string.
  def exempt_bump:
    bump_version as $v
    | (.repo != "boonty-io/ai-config" and .repo != "boonty-io/.github"
       and .cross_repo == false
       and (.head_ref == ("chore/bump-ai-config-v" + $v)
            or .head_ref == "chore/bump-ai-config-latest"));
  # boonty-io/.github pin-bump PR (.github/workflows/pin-bump.yml), on the facts:
  # the title names one full 40-hex sha, the branch is the stable
  # chore/bump-boonty-github, the head is not a fork, and the repo is a
  # consumer (ai-config is one; boonty-io/.github is not). The content is never
  # trusted from the facts: the PR passes only when
  # scripts/pin-bump-reproduces.sh reproduced it (<bump-reproduces> = true).
  def pin_bump_sha:
    (.title | capture("\\Achore\\(ci\\): bump boonty-io/\\.github to (?<s>[0-9a-f]{40})\\z").s);
  def exempt_pin_bump:
    pin_bump_sha as $s
    | (.repo != "boonty-io/.github"
       and .cross_repo == false
       and .head_ref == "chore/bump-boonty-github");
  # crm release PR (crm .github/workflows/release.yml, crm D58), on the facts:
  # opened by the boonty-automation App (a login with a slash is no user
  # account), branch release/<run>-<attempt>, title naming one version, into
  # main, not a fork. A writer can still push to that branch, so the content
  # is held to the release shape: package.json changes its version line and
  # nothing else, to the title version; CHANGELOG.md only gains lines,
  # among them the heading of that version; src/lib/whats-new.json only gains
  # lines; changelog fragments under changes/ are only removed. No rename,
  # no other file. What it lets through unreviewed is added text in the two
  # data files.
  def release_version:
    (.title | capture("\\Achore\\(release\\): v(?<v>[0-9]+\\.[0-9]+\\.[0-9]+)\\z").v);
  def changed_lines: [.patch | split("\n")[] | select(test("\\A[-+]"))];
  def release_file_ok($v):
    .previous_filename == null
    and ((.filename == "CHANGELOG.md" and .status == "modified" and .deletions == 0
          and (.patch | type) == "string"
          and any(.patch | split("\n")[]; startswith("+## " + $v + " ")))
      or (.filename == "src/lib/whats-new.json" and .status == "modified" and .deletions == 0)
      or (.filename == "package.json" and .status == "modified"
          and .additions == 1 and .deletions == 1 and (.patch | type) == "string"
          and (changed_lines
               | length == 2
                 and (.[0] | test("\\A-  \"version\": \"[0-9]+\\.[0-9]+\\.[0-9]+\",\\z"))
                 and .[1] == ("+  \"version\": \"" + $v + "\",")))
      or ((.filename | test("\\Achanges/[^\n]+\\.md\\z")) and .filename != "changes/README.md"
          and .status == "removed" and .additions == 0));
  def exempt_release($base):
    release_version as $v
    | (.repo == "boonty-io/crm"
       and $base == "main"
       and .cross_repo == false
       and .author == "app/boonty-automation"
       and (.head_ref | test("\\Arelease/[0-9]+-[0-9]+\\z"))
       and (.files | type) == "array"
       and (.files | length) > 0
       and (.files | length) == .changed_files
       and ([.files[] | select(.filename == "package.json")] | length) == 1
       and all(.files[]; release_file_ok($v)));
'

out() { # out <state> <description>
  echo "state=$1"
  printf 'description=%s\n' "$(printf '%s' "$2" | tr -d '\r\n' | cut -c1-140)"
  exit 0
}

body="$(jq -r --arg m "$MARKER" --rawfile w "$writers" '
  ($w | split("\n") | map(select(length > 0))) as $ok
  | [.[] | select((.body // "") | startswith($m))
         | select(.user.login as $l | $ok | index($l))]
  | sort_by(.updated_at // .created_at // "") | last | .body // empty' "$comments")"
[ -n "$body" ] || {
  # Anything unreadable or missing fails the predicate and stays pending.
  if [ -n "$facts" ] && [ -s "$facts" ] &&
     jq -e --arg base "$base" "$RULES exempt_learnings(\$base)" "$facts" >/dev/null 2>&1; then
    out success "exempt: learnings PR, $(jq -r '.files | length' "$facts") file(s) under shared-learnings/, no gate receipt needed"
  fi
  if [ "$bump_ok" = true ] && [ -n "$facts" ] && [ -s "$facts" ] &&
     jq -e "$RULES exempt_bump" "$facts" >/dev/null 2>&1; then
    out success "exempt: ai-config bump v$(jq -r "$RULES bump_version" "$facts") reproduced by boonty-ai sync"
  fi
  if [ "$bump_ok" = true ] && [ -n "$facts" ] && [ -s "$facts" ] &&
     jq -e "$RULES exempt_pin_bump" "$facts" >/dev/null 2>&1; then
    out success "exempt: boonty-io/.github pin bump to $(jq -r "$RULES pin_bump_sha" "$facts" | cut -c1-12) reproduced by pin-bump.sh"
  fi
  if [ -n "$facts" ] && [ -s "$facts" ] &&
     jq -e --arg base "$base" "$RULES exempt_release(\$base)" "$facts" >/dev/null 2>&1; then
    out success "exempt: crm release v$(jq -r "$RULES release_version" "$facts") by boonty-automation, $(jq -r '.files | length' "$facts") file(s), no gate receipt needed"
  fi
  out pending "no gate receipt on this PR yet (boonty-ai gate publish)"
}
[[ "$content" =~ ^[0-9a-f]{64}$ ]] || out failure "could not compute the content hash of this head"

json="$(printf '%s\n' "$body" | awk '/^```json[[:space:]]*$/{f=1;next} f&&/^```/{exit} f')"
receipt="$(printf '%s' "$json" | jq -ce 'select(type == "object" and .v == 1 and (.gates | type) == "object")' 2>/dev/null)" \
  || out failure "gate receipt comment is unreadable; re-run boonty-ai gate publish"

roster="$(jq -r '.roster // "full" | tostring' <<<"$receipt")"
case "$roster" in
  full) ;;
  lean)
    # Never judged as 4/4: code-review only, then the same base and diff
    # binding, then the server's own docs-only measure.
    jq -e "$RULES lean_gates_ok" <<<"$receipt" >/dev/null 2>&1 \
      || out failure "lean receipt must carry code-review pass and nothing else; re-run boonty-ai gate publish"
    got_base="$(jq -r '.base // "" | tostring' <<<"$receipt")"
    [ -n "$base" ] && [ "${got_base#origin/}" = "$base" ] \
      || out failure "gated against base '${got_base}', PR targets '${base}'; re-gate"
    want="$(jq -r '.content_sha256 // "" | tostring' <<<"$receipt")"
    [ "$want" = "$content" ] \
      || out failure "diff changed since the gates ran (receipt ${want:0:12}, head ${content:0:12}); re-gate"
    [ "$docs_only" = true ] \
      || out failure "lean receipt, but this diff is not docs-only as measured here; run the four gates"
    out success "lean receipt: code-review pass on a docs-only diff (${content:0:12}); a human merges"
    ;;
  *) out failure "unknown roster '${roster:0:20}' in the gate receipt; re-run boonty-ai gate publish" ;;
esac

short_of=""
for g in $GATES; do
  v="$(jq -r --arg g "$g" '.gates[$g] // "missing" | tostring' <<<"$receipt")"
  [ "$v" = pass ] || short_of="${short_of:+$short_of, }$g=$v"
done
[ -z "$short_of" ] || out failure "gates not all pass: $short_of"

got_base="$(jq -r '.base // "" | tostring' <<<"$receipt")"
[ -n "$base" ] && [ "${got_base#origin/}" = "$base" ] \
  || out failure "gated against base '${got_base}', PR targets '${base}'; re-gate"

want="$(jq -r '.content_sha256 // "" | tostring' <<<"$receipt")"
[ "$want" = "$content" ] \
  || out failure "diff changed since the gates ran (receipt ${want:0:12}, head ${content:0:12}); re-gate"
out success "4/4 gates pass for this diff (${content:0:12})"
