#!/usr/bin/env bash
# Tests for scripts/gates-verify-facts.sh, with `gh` replaced by a stub on PATH.
# Run: test/gates-verify-facts.test.sh
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
sut="$here/../scripts/gates-verify-facts.sh"
work="$(mktemp -d)"; trap 'rm -rf "$work"' EXIT
HEAD=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
MOVED=bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb

# The stub answers the three reads the script makes. Each can be made to fail
# (STUB_*_FAIL=1) or to report another head (STUB_VIEW_HEAD, STUB_AGAIN_HEAD).
mkdir -p "$work/bin"
cat > "$work/bin/gh" <<'STUB'
#!/usr/bin/env bash
case "$*" in
  "pr view "*"--json title,isCrossRepository,changedFiles,headRefOid,headRefName,author"*)
    [ "${STUB_VIEW_FAIL:-}" = 1 ] && exit 1
    printf '{"title":"docs(shared-learnings): add x","isCrossRepository":false,"changedFiles":3,"headRefOid":"%s","headRefName":"docs/learning-x","author":{"login":"app/boonty-automation","is_bot":true}}\n' "$STUB_VIEW_HEAD" ;;
  "pr view "*"--json headRefOid --jq .headRefOid"*)
    [ "${STUB_AGAIN_FAIL:-}" = 1 ] && exit 1
    echo "$STUB_AGAIN_HEAD" ;;
  "api repos/"*"/pulls/"*"/files --paginate"*)
    # Raw pulls/files entries, filtered by the script's own --jq as gh would.
    filter=""; prev=""; for a in "$@"; do [ "$prev" = --jq ] && filter="$a"; prev="$a"; done
    page1='[{"filename":"shared-learnings/a.md","status":"modified","additions":1,"deletions":0,"changes":1,"sha":"x","patch":"@@ -1 +1 @@\n+a"}]'
    page2='[{"filename":"shared-learnings/b.md","previous_filename":"shared-learnings/c.md","status":"renamed","additions":0,"deletions":0,"changes":0,"sha":"y"},
            {"filename":"package.json","status":"modified","additions":1,"deletions":1,"changes":2,"sha":"z","patch":"@@ -1 +1 @@\n-v1\n+v2"}]'
    jq -c "$filter" <<<"$page1"
    [ "${STUB_FILES_FAIL:-}" = 1 ] && exit 1
    jq -c "$filter" <<<"$page2" ;;
  *) echo "stub gh: unexpected call: $*" >&2; exit 99 ;;
esac
STUB
chmod +x "$work/bin/gh"

fail=0; n=0
case_() { # <name> <want: facts|none> [VAR=value ...]
  n=$((n + 1)); local name="$1" want="$2"; shift 2
  rm -f "$work/facts.json"
  local printed
  printed="$(env PATH="$work/bin:$PATH" STUB_VIEW_HEAD="$HEAD" STUB_AGAIN_HEAD="$HEAD" "$@" \
    "$sut" boonty-io/ai-config 7 "$HEAD" "$work/facts.json" 2>/dev/null)"; local rc=$?
  local ok=1
  if [ "$want" = facts ]; then
    [ "$rc" = 0 ] && [ "$printed" = "$work/facts.json" ] &&
      jq -e '.repo == "boonty-io/ai-config" and .title == "docs(shared-learnings): add x" and .head_ref == "docs/learning-x"
             and .cross_repo == false and .changed_files == 3 and .author == "app/boonty-automation"
             and .files == [{"filename":"shared-learnings/a.md","previous_filename":null,"status":"modified","additions":1,"deletions":0,"patch":null},
                            {"filename":"shared-learnings/b.md","previous_filename":"shared-learnings/c.md","status":"renamed","additions":0,"deletions":0,"patch":null},
                            {"filename":"package.json","previous_filename":null,"status":"modified","additions":1,"deletions":1,"patch":"@@ -1 +1 @@\n-v1\n+v2"}]' \
        "$work/facts.json" >/dev/null 2>&1 || ok=0
  else
    [ "$rc" = 0 ] && [ -z "$printed" ] && [ ! -e "$work/facts.json" ] || ok=0
  fi
  if [ "$ok" = 1 ]; then echo "✓ $name → $want"; else echo "✗ $name: want $want, rc=$rc printed='$printed'"; fail=$((fail + 1)); fi
}
case_ "every read succeeds on the same head" facts
case_ "the first view reports another head" none STUB_VIEW_HEAD="$MOVED"
case_ "the head moved before the second read" none STUB_AGAIN_HEAD="$MOVED"
case_ "the first view fails" none STUB_VIEW_FAIL=1
case_ "the file list fails after a first page" none STUB_FILES_FAIL=1
case_ "the second head read fails" none STUB_AGAIN_FAIL=1
echo; echo "$((n - fail))/$n passed"
[ "$fail" -eq 0 ]
