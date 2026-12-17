#!/bin/sh
# Compares the JSON activity index at <base-ref> with the working tree's compact index on a copy of
# ~/.usage-bar/activity-index.json (override with ACTIVITY_INDEX). The original is never modified.
# Both builds read the real transcripts, as the app does. Prints size, time and memory, then checks
# that every panel figure (all periods, history offsets, accounts and chart buckets) matches.
# Usage: scripts/activity-index-bench.sh <base-ref>    e.g. 8ce2c3c
set -eu
cd "$(dirname "$0")/.."
[ $# -eq 1 ] || { echo "usage: $0 <git ref with the JSON index>"; exit 2; }
SOURCE="${ACTIVITY_INDEX:-$HOME/.usage-bar/activity-index.json}"
[ -f "$SOURCE" ] || { echo "No JSON index at $SOURCE"; exit 1; }
export CLANG_MODULE_CACHE_PATH="${TMPDIR:-/tmp}/usage-bar-clang-cache"
export SWIFT_MODULE_CACHE_PATH="${TMPDIR:-/tmp}/usage-bar-swift-cache"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/usage-bar-index-bench.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT

git show "$1:Sources/Activity.swift" > "$WORK/OldActivity.swift"
xcrun swiftc -O Sources/Models.swift Sources/Workspaces.swift "$WORK/OldActivity.swift" Tests/ActivityIndexBench.swift -o "$WORK/old"
xcrun swiftc -O -D NEW_INDEX Sources/Models.swift Sources/Workspaces.swift Sources/Activity.swift Sources/ModelPrices.swift Tests/ActivityIndexBench.swift -o "$WORK/new"
cp "$SOURCE" "$WORK/old.json"
cp "$SOURCE" "$WORK/legacy.json"
# Responses written after the copy are excluded, so both builds see the same history.
NOW="${NOW:-$(( $(stat -f %m "$SOURCE") - 600 ))}"

echo "== before ($1): first load"; "$WORK/old" "$WORK/old.json" "$WORK/none" "$NOW" "$WORK/old.txt"
echo "== before ($1): restart"; "$WORK/old" "$WORK/old.json" "$WORK/none" "$NOW" "$WORK/old-restart.txt"
echo "== after: migration"; "$WORK/new" "$WORK/index.bin" "$WORK/legacy.json" "$NOW" "$WORK/new.txt"
echo "== after: restart"; "$WORK/new" "$WORK/index.bin" "$WORK/legacy.json" "$NOW" "$WORK/restart.txt"

for result in new restart; do
  sed -E 's/ cost=[^ ]+//' "$WORK/old.txt" > "$WORK/a"
  sed -E 's/ cost=[^ ]+//' "$WORK/$result.txt" > "$WORK/b"
  if cmp -s "$WORK/a" "$WORK/b"; then
    paste -d '\n' "$WORK/old.txt" "$WORK/$result.txt" | sed -nE 's/.* cost=([^ ]+).*/\1/p' | paste - - |
      awk -v name="$result" '{ d = $1 - $2; if (d < 0) d = -d; if (d > max) max = d }
        END { printf "%s: %d figures, tokens identical, largest cost difference $%.6f\n", name, NR, max }'
  else
    echo "$result: token figures differ"; diff "$WORK/a" "$WORK/b" | head -20; exit 1
  fi
done
