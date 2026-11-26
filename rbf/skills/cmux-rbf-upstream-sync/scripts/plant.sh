#!/bin/bash
# plant.sh <rev> <op> [<op> …] — print a git tree id: <rev>'s tree with planted changes, for the tools' controls.
# Writes only unreferenced objects (blobs and trees) into the shared git dir, through a temporary index, as
# fork-delta.py's --merged-dir does. No ref moves, no working tree.
#   del-line:<path>:<n>        delete line n of <path>
#   dup-line:<path>:<n>        insert a copy of line n right after it
#   put-line:<path>:<n>:<text> insert <text> as a new line before line n
#   rm:<path>                  remove <path>
#   cp:<from-rev>:<path>       take <path> as it is on <from-rev>
#   mv:<old>:<new>             move <old> to <new>
set -euo pipefail
G="${SYNC_GIT_DIR:?set SYNC_GIT_DIR, see the skill Set up}"
rev="$1"; shift
tmp="$(mktemp -d "${TMPDIR:-/tmp}/plant.XXXXXX")"
export GIT_INDEX_FILE="$tmp/index"
git --git-dir=$G read-tree "$rev"
for op in "$@"; do
  kind="${op%%:*}"; rest="${op#*:}"
  case "$kind" in
    del-line|dup-line)
      path="${rest%:*}"; n="${rest##*:}"
      if [ "$kind" = del-line ]; then script="${n}d"; else script="${n}p"; fi
      blob="$(git --git-dir=$G show "$rev:$path" | sed "$script" | git --git-dir=$G hash-object -w --stdin)"
      git --git-dir=$G update-index --cacheinfo "100644,$blob,$path" ;;
    put-line)
      path="${rest%%:*}"; rest2="${rest#*:}"; n="${rest2%%:*}"; text="${rest2#*:}"
      blob="$(git --git-dir=$G show "$rev:$path" | PLANT_TEXT="$text" awk -v n="$n" 'NR==n{print ENVIRON["PLANT_TEXT"]} {print}' | git --git-dir=$G hash-object -w --stdin)"
      git --git-dir=$G update-index --cacheinfo "100644,$blob,$path" ;;
    rm) git --git-dir=$G update-index --force-remove "$rest" ;;
    cp)
      from="${rest%%:*}"; path="${rest#*:}"
      blob="$(git --git-dir=$G rev-parse "$from:$path")"
      git --git-dir=$G update-index --add --cacheinfo "100644,$blob,$path" ;;
    mv)
      old="${rest%%:*}"; new="${rest#*:}"
      blob="$(git --git-dir=$G rev-parse "$rev:$old")"
      git --git-dir=$G update-index --force-remove "$old"
      git --git-dir=$G update-index --add --cacheinfo "100644,$blob,$new" ;;
    *) echo "plant.sh: unknown op $op" >&2; exit 2 ;;
  esac
done
git --git-dir=$G write-tree
command rm -rf "${tmp:?}"
