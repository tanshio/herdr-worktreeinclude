#!/usr/bin/env bash
# herdr worktree.created hook.
#
# Copies files from the source repository into the newly created worktree,
# following the same rule as Claude Code's .worktreeinclude: a file is copied
# only if it matches a pattern in <repo>/.worktreeinclude (gitignore syntax)
# AND is gitignored in the source repository. Tracked files are never copied
# because the fresh checkout already contains them.
set -uo pipefail

json="${HERDR_PLUGIN_EVENT_JSON:-}"
echo "event=${HERDR_PLUGIN_EVENT:-unknown} cwd=$PWD"
echo "payload=$json"

if [ -z "$json" ]; then
  echo "no event payload; nothing to do"
  exit 0
fi

# Read the first present string value from the payload, given dotted paths.
get_field() {
  if command -v jq >/dev/null 2>&1; then
    local expr="" p
    for p in "$@"; do expr="${expr}.${p} // "; done
    printf '%s' "$json" | jq -r "${expr}empty" 2>/dev/null
  else
    printf '%s' "$json" | python3 -c '
import json, sys
d = json.load(sys.stdin)
for path in sys.argv[1:]:
    v = d
    for k in path.split("."):
        v = v.get(k) if isinstance(v, dict) else None
        if v is None:
            break
    if isinstance(v, str) and v:
        print(v)
        break
' "$@" 2>/dev/null
  fi
}

repo_root=$(get_field data.workspace.worktree.repo_root repo_root)
checkout=$(get_field data.workspace.worktree.checkout_path data.worktree.path checkout_path)
repo_root="${repo_root%/}"
checkout="${checkout%/}"

if [ -z "$repo_root" ] || [ -z "$checkout" ]; then
  echo "could not read repo_root/checkout_path from payload; see payload above"
  exit 0
fi
if [ ! -d "$repo_root" ] || [ ! -d "$checkout" ]; then
  echo "repo_root or checkout_path does not exist: $repo_root / $checkout"
  exit 0
fi

cd "$repo_root" || exit 1
if [ ! -f .worktreeinclude ]; then
  echo "no .worktreeinclude in $repo_root; nothing to copy"
  exit 0
fi

# Other worktree checkouts of the same repo may live inside repo_root
# (e.g. .worktrees/<branch>); never treat their files as copy sources.
other_worktrees=$(git worktree list --porcelain 2>/dev/null \
  | sed -n 's/^worktree //p' | grep -vFx "$repo_root" || true)

copied=0
while IFS= read -r -d '' f; do
  case "/$f/" in */node_modules/*) continue ;; esac
  abs="$repo_root/$f"
  skip=0
  while IFS= read -r wt; do
    [ -n "$wt" ] || continue
    case "$abs" in "$wt"/*) skip=1; break ;; esac
  done <<<"$other_worktrees"
  [ "$skip" -eq 1 ] && continue
  mkdir -p "$checkout/$(dirname "$f")"
  cp -p "$abs" "$checkout/$f"
  echo "copied: $f"
  copied=$((copied + 1))
done < <(git ls-files -z --others --ignored --exclude-from=.worktreeinclude 2>/dev/null \
  | git check-ignore -z --stdin 2>/dev/null || true)

echo "done: copied $copied file(s) into $checkout"
