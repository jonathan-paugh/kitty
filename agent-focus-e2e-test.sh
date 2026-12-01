#!/usr/bin/bash
# End-to-end test: the agent commands against a kitty running the new code.
# Points the agent scripts at a throwaway dev kitty via KITTY_LISTEN_ON, so what
# is exercised is the real script, the real kitten client and the new server.
cd "$(dirname "$0")" || exit 1

KITTY="${KITTY_BIN:-./kitty/launcher/kitty}"
SOCK=/tmp/kitty-agent-e2e.sock
export KITTY_LISTEN_ON="unix:$SOCK"
export KITTY_WINDOW_ID=1

pass=0
fail=0

check() {
  local name="$1" expected="$2" actual="$3"
  if [ "$expected" = "$actual" ]; then
    printf '  \033[32mPASS\033[0m %-50s %s\n' "$name" "$actual"
    pass=$((pass + 1))
  else
    printf '  \033[31mFAIL\033[0m %-50s expected=%s actual=%s\n' "$name" "$expected" "$actual"
    fail=$((fail + 1))
  fi
}

groups() {
  kitten @ ls 2>/dev/null | python3 -c 'import json,sys; print(json.load(sys.stdin)[0]["tabs"][0]["groups"])'
}

active_window() {
  kitten @ ls 2>/dev/null | python3 -c '
import json, sys
for t in json.load(sys.stdin)[0]["tabs"]:
    for w in t["windows"]:
        if w.get("is_active"):
            print(w["id"]); raise SystemExit
print("none")'
}

orig_active=$(xprop -root _NET_ACTIVE_WINDOW | awk '{print $NF}')

rm -f "$SOCK"
"$KITTY" --config NONE --listen-on "unix:$SOCK" -o allow_remote_control=yes \
  -o enabled_layouts=splits --title AGENT-E2E sh -c 'sleep 600' \
  >/tmp/kitty-agent-e2e.log 2>&1 &
kitty_pid=$!

for _ in $(seq 1 60); do
  [ -S "$SOCK" ] && kitten @ ls >/dev/null 2>&1 && break
  sleep 0.25
done
if ! kitten @ ls >/dev/null 2>&1; then
  echo "dev kitty failed to start:"; cat /tmp/kitty-agent-e2e.log; kill $kitty_pid 2>/dev/null; exit 1
fi

# Every launch below must run against an UNFOCUSED kitty, which is the situation
# the whole change is about.
wmctrl -i -a "$orig_active" 2>/dev/null
sleep 1.5
base_active=$(xprop -root _NET_ACTIVE_WINDOW | awk '{print $NF}')

echo "baseline groups: $(groups)  active_window=$(active_window)"
echo

base_win=$(active_window)
echo "--- agent split open (background monitor panel)"
split_id=$(agent split open --location hsplit -- sh -c 'sleep 300' 2>&1 | tail -1)
sleep 0.5
check "split created" "2" "$split_id"
check "split did not take the in-kitty focus" "$base_win" "$(active_window)"
check "split did not activate the OS window" "$base_active" "$(xprop -root _NET_ACTIVE_WINDOW | awk '{print $NF}')"

echo
echo "--- agent split open --location up (the move_to_screen_edge focus round trip)"
edge_id=$(agent split open --location up -- sh -c 'sleep 300' 2>&1 | tail -1)
sleep 0.8
check "edge split created" "3" "$edge_id"
check "focus round trip landed back on the parent" "$base_win" "$(active_window)"
check "edge round trip did not activate the OS window" "$base_active" "$(xprop -root _NET_ACTIVE_WINDOW | awk '{print $NF}')"

echo
echo "--- agent overlay run over the ACTIVE window (should focus, in kitty only)"
overlay_out=$(agent overlay run --auto-exit -- echo e2e-overlay-marker 2>&1)
check "overlay ran the command" "yes" "$(echo "$overlay_out" | grep -q e2e-overlay-marker && echo yes || echo no)"
check "overlay did not activate the OS window" "$base_active" "$(xprop -root _NET_ACTIVE_WINDOW | awk '{print $NF}')"

echo
echo "--- agent overlay run --target a BACKGROUND window (must not steal focus)"
kitten @ launch --type=window --location=hsplit --focus-if-active sh -c 'sleep 300' >/dev/null
bg_id=$(kitten @ ls | python3 -c 'import json,sys; print(max(w["id"] for t in json.load(sys.stdin)[0]["tabs"] for w in t["windows"]))')
before_bg=$(active_window)
agent overlay run --target "$bg_id" --auto-exit -- echo bg-overlay >/dev/null 2>&1 &
overlay_job=$!
sleep 2.5
check "focus stayed where it was" "$before_bg" "$(active_window)"
check "background overlay did not activate the OS window" "$base_active" "$(xprop -root _NET_ACTIVE_WINDOW | awk '{print $NF}')"
wait $overlay_job 2>/dev/null

echo
echo "--- terminal-status-bar open (programmatic background panel)"
before_windows=$(kitten @ ls | python3 -c 'import json,sys; print(len([w for t in json.load(sys.stdin)[0]["tabs"] for w in t["windows"]]))')
before_bar=$(active_window)
KITTY_STATUS_BAR= terminal-status-bar open 1 >/dev/null 2>&1
sleep 1
after_windows=$(kitten @ ls | python3 -c 'import json,sys; print(len([w for t in json.load(sys.stdin)[0]["tabs"] for w in t["windows"]]))')
check "status bar window opened" "$((before_windows + 1))" "$after_windows"
check "status bar did not take the in-kitty focus" "$before_bar" "$(active_window)"
check "status bar did not activate the OS window" "$base_active" "$(xprop -root _NET_ACTIVE_WINDOW | awk '{print $NF}')"

echo
echo "--- glow-edit preview split (EDITOR stubbed so it exits at once)"
scratch=$(mktemp --tmpdir glow-edit-e2e-XXXXXX.md)
echo "# e2e" > "$scratch"
before_glow=$(active_window)
EDITOR=true glow-edit "$scratch" >/dev/null 2>&1
sleep 0.5
check "glow-edit left the in-kitty focus alone" "$before_glow" "$(active_window)"
check "glow-edit did not activate the OS window" "$base_active" "$(xprop -root _NET_ACTIVE_WINDOW | awk '{print $NF}')"
rm -f "$scratch"

echo
echo "final groups: $(groups)"
kill $kitty_pid 2>/dev/null
rm -f "$SOCK"
wmctrl -i -a "$orig_active" 2>/dev/null

echo
echo "passed=$pass failed=$fail"
