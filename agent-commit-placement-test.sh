#!/usr/bin/bash
# Reported: `agent commit` opened its overlay on whichever kitty window the user was
# looking at, not on the window that spawned it. That path never went through
# `agent overlay` — it is `kitten commit.py`, which does its own remote-control
# launches — so the earlier fix did not reach it.
#
# Reproduced the same way as the overlay bug: parent in tab 1, tab 2 active.
cd "$(dirname "$0")" || exit 1

KITTY="$HOME/.local/kitty.app/bin/kitty"
SOCK=/tmp/kitty-commit-place.sock
AT=(kitten @ --to "unix:$SOCK")

pass=0
fail=0
check() {
  local name="$1" expected="$2" actual="$3"
  if [ "$expected" = "$actual" ]; then
    printf '  \033[32mPASS\033[0m %-48s %s\n' "$name" "$actual"; pass=$((pass + 1))
  else
    printf '  \033[31mFAIL\033[0m %-48s expected=%s actual=%s\n' "$name" "$expected" "$actual"; fail=$((fail + 1))
  fi
}

tabs_of_new_windows() {   # tab ids holding any window other than 1 and 2, deduped
  "${AT[@]}" ls 2>/dev/null | python3 -c '
import json, sys
seen = []
for osw in json.load(sys.stdin):
    for t in osw["tabs"]:
        for w in t["windows"]:
            if w["id"] not in (1, 2) and t["id"] not in seen:
                seen.append(t["id"])
print(",".join(str(x) for x in seen) if seen else "none")'
}
count_new_windows() {
  "${AT[@]}" ls 2>/dev/null | python3 -c \
    'import json,sys; print(len([w for o in json.load(sys.stdin) for t in o["tabs"] for w in t["windows"] if w["id"] not in (1,2)]))'
}
close_new_windows() {
  "${AT[@]}" ls 2>/dev/null | python3 -c '
import json, sys
for o in json.load(sys.stdin):
    for t in o["tabs"]:
        for w in t["windows"]:
            if w["id"] not in (1, 2):
                print(w["id"])' | while read -r wid; do
    "${AT[@]}" close-window --match "id:$wid" 2>/dev/null
  done
}

# A scratch repo with something staged, so lazygit and micro have real content.
repo=$(mktemp -d --tmpdir commit-place-XXXXXX)
git -C "$repo" init -q
printf 'hello\n' > "$repo/file.txt"
git -C "$repo" add file.txt

orig_active=$(xprop -root _NET_ACTIVE_WINDOW | awk '{print $NF}')

rm -f "$SOCK"
"$KITTY" --config NONE --listen-on "unix:$SOCK" -o allow_remote_control=yes \
  -o enabled_layouts=splits --title COMMIT-PLACE sh -c 'sleep 300' >/tmp/kitty-commit-place.log 2>&1 &
kpid=$!
for _ in $(seq 1 60); do
  [ -S "$SOCK" ] && "${AT[@]}" ls >/dev/null 2>&1 && break
  sleep 0.25
done
if ! "${AT[@]}" ls >/dev/null 2>&1; then
  echo "probe kitty failed to start"; kill $kpid 2>/dev/null; exit 1
fi

"${AT[@]}" launch --type=tab sh -c 'sleep 300' >/dev/null 2>&1
sleep 1
parent_tab=$("${AT[@]}" ls | python3 -c \
  'import json,sys; print(next(t["id"] for o in json.load(sys.stdin) for t in o["tabs"] for w in t["windows"] if w["id"]==1))')
active=$("${AT[@]}" ls | python3 -c \
  'import json,sys; print(next(t["id"] for o in json.load(sys.stdin) for t in o["tabs"] if t.get("is_active")))')
echo "parent window 1 is in tab $parent_tab; active tab is $active"
if [ "$parent_tab" = "$active" ]; then
  echo "SETUP FAILED: nothing to distinguish"; kill $kpid 2>/dev/null; exit 1
fi
echo

KITTY_LISTEN_ON="unix:$SOCK" KITTY_WINDOW_ID=1 \
  agent commit "$repo" -m "placement test" >/dev/null 2>&1 &
job=$!
sleep 4

check "agent commit opened its two panes" "2" "$(count_new_windows)"
check "both landed in the PARENT's tab" "$parent_tab" "$(tabs_of_new_windows)"

close_new_windows
sleep 1
kill $job 2>/dev/null
wait $job 2>/dev/null
kill $kpid 2>/dev/null
rm -f "$SOCK"
rm -rf "$repo"
wmctrl -i -a "$orig_active" 2>/dev/null

echo
echo "passed=$pass failed=$fail"
