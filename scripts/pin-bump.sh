#!/usr/bin/env bash
# pin-bump.sh <consumer-dir> <new-sha> <shared-dir>
#
# Moves a consumer's pins on boonty-io/.github to <new-sha>. A pin is a line
#   uses: boonty-io/.github/<path>@<sha> # main
# (optionally `- uses:`, optionally quoted) in <consumer-dir>/.github/workflows/
# or <consumer-dir>/.github/actions/**. Only those lines change, and only their
# sha; comments and every other line stay byte for byte.
#
# <shared-dir> is a clone of boonty-io/.github with full history. Refused
# (exit 1, reason on stderr, nothing written) when:
#   - the consumer has no pin;
#   - a pin's ref is not a 40-hex commit sha;
#   - the pins name more than one sha (on-demand-guard's one-ref rule);
#   - the current pin is not an ancestor of <new-sha> (a downgrade, or a commit
#     the shared repo does not know);
#   - <new-sha> is not on main (origin/main, else main) of <shared-dir>.
# Exit 3: every pin already is <new-sha>, nothing to do. Exit 2: usage.
# Network-free. Tested by test/pin-bump.test.sh; gates-verify reproduces a bump
# PR with it.
set -euo pipefail

[ "$#" = 3 ] || { echo "usage: pin-bump.sh <consumer-dir> <new-sha> <shared-dir>" >&2; exit 2; }
dir="$1"; new="$2"; shared="$3"
[[ "$new" =~ ^[0-9a-f]{40}$ ]] || { echo "pin-bump.sh: target '$new' is not a 40-hex sha" >&2; exit 2; }
refuse() { echo "pin-bump.sh: $*" >&2; exit 1; }

# The line shape of a pin, up to and including the `@` before the ref.
head_re="^[[:space:]]*(-[[:space:]]+)?uses:[[:space:]]*['\"]?boonty-io/\\.github/[^@'\"[:space:]]+@"

files=()
while IFS= read -r -d '' f; do files+=("$f"); done < <(
  find "$dir/.github/workflows" "$dir/.github/actions" -type f \( -name '*.yml' -o -name '*.yaml' \) -print0 2>/dev/null | sort -z)
[ "${#files[@]}" -gt 0 ] || refuse "no boonty-io/.github pin under $dir/.github (no workflow or action file)"

refs="$(grep -hEo "${head_re}[^'\"[:space:]#]+" "${files[@]}" | sed -E 's/.*@//' | sort -u || true)"
[ -n "$refs" ] || refuse "no boonty-io/.github pin under $dir/.github"
while IFS= read -r r; do
  [[ "$r" =~ ^[0-9a-f]{40}$ ]] || refuse "pin ref '$r' is not a commit sha"
done <<<"$refs"
[ "$(wc -l <<<"$refs" | tr -d ' ')" = 1 ] || refuse "the pins name more than one sha: $(tr '\n' ' ' <<<"$refs")"
old="$refs"
[ "$old" != "$new" ] || { echo "pin-bump.sh: already at $new" >&2; exit 3; }

main="$(git -C "$shared" rev-parse --verify -q origin/main || git -C "$shared" rev-parse --verify -q main)" \
  || refuse "no main in $shared"
git -C "$shared" merge-base --is-ancestor "$new" "$main" 2>/dev/null || refuse "$new is not on main of boonty-io/.github"
git -C "$shared" merge-base --is-ancestor "$old" "$new" 2>/dev/null \
  || refuse "current pin $old is not an ancestor of $new (downgrade, or unknown commit)"

for f in "${files[@]}"; do
  grep -qE "${head_re}${old}" "$f" || continue
  sed -E "s#(${head_re})${old}#\\1${new}#" "$f" > "$f.pin-bump" && mv "$f.pin-bump" "$f"
done
echo "pin-bump.sh: $old -> $new"
