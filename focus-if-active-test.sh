#!/usr/bin/bash
# Behavioural test for launch --focus-if-active.
# Drives a throwaway dev kitty instance built from this tree. Must run OUTSIDE
# the claude sandbox (needs DRI for the GL context).
cd "$(dirname "$0")" || exit 1

KITTY="${KITTY_BIN:-./kitty/launcher/kitty}"
KITTEN="${KITTEN_BIN:-./kitty/launcher/kitten}"
SOCK=/tmp/kitty-focus-if-active-test.sock
AT=("$KITTEN" @ --to "unix:$SOCK")

pass=0
fail=0

orig_active=$(xprop -root _NET_ACTIVE_WINDOW | awk '{print $NF}')
orig_desktop=$(wmctrl -d | awk '$2=="*"{print $1}')

state() {
  "${AT[@]}" ls 2>/dev/null | python3 -c '
import json, sys
try:
    d = json.load(sys.stdin)
except Exception:
    print("NO-STATE"); raise SystemExit
out = []
for osw in d:
    for t in osw["tabs"]:
        active_win = next((w["id"] for w in t["windows"] if w.get("is_active")), None)
        out.append("tab%s%s groups=%s active_win=%s" % (
            t["id"], "*" if t.get("is_active") else "", t.get("groups"), active_win))
print(" | ".join(out))
'
}

active_window() {
  "${AT[@]}" ls 2>/dev/null | python3 -c '
import json, sys
d = json.load(sys.stdin)
for osw in d:
    for t in osw["tabs"]:
        if t.get("is_active"):
            for w in t["windows"]:
                if w.get("is_active"):
                    print(w["id"]); raise SystemExit
print("none")
'
}

check() {
  local name="$1" expected="$2" actual="$3"
  if [ "$expected" = "$actual" ]; then
    printf '  \033[32mPASS\033[0m %-52s %s\n' "$name" "$actual"
    pass=$((pass + 1))
  else
    printf '  \033[31mFAIL\033[0m %-52s expected=%s actual=%s\n' "$name" "$expected" "$actual"
    fail=$((fail + 1))
  fi
}

rm -f "$SOCK"
"$KITTY" --config NONE --listen-on "unix:$SOCK" -o allow_remote_control=yes \
  -o enabled_layouts=splits --title FOCUS-IF-ACTIVE-TEST sh -c 'sleep 600' \
  >/tmp/kitty-focus-test.log 2>&1 &
kitty_pid=$!

for _ in $(seq 1 60); do
  [ -S "$SOCK" ] && "${AT[@]}" ls >/dev/null 2>&1 && break
  sleep 0.25
done
if ! "${AT[@]}" ls >/dev/null 2>&1; then
  echo "dev kitty failed to start:"; cat /tmp/kitty-focus-test.log; kill $kitty_pid 2>/dev/null; exit 1
fi

# The dev kitty grabs focus when it maps. Hand focus back so every launch below
# runs against an UNFOCUSED kitty, which is the situation the flag is for.
wmctrl -i -a "$orig_active" 2>/dev/null
sleep 1.5
base_active=$(xprop -root _NET_ACTIVE_WINDOW | awk '{print $NF}')

echo "baseline: $(state)"
echo "os focus: orig=$orig_active after-handback=$base_active desktop=$orig_desktop"
echo

echo "--- in-kitty focus semantics"
check "baseline active window" "1" "$(active_window)"

split=$("${AT[@]}" launch --type=window --location=hsplit --focus-if-active sh -c 'sleep 600')
check "split: created" "2" "$split"
check "split: active window unchanged" "1" "$(active_window)"

ov_active=$("${AT[@]}" launch --type=overlay --next-to id:1 --focus-if-active sh -c 'sleep 600')
check "overlay over ACTIVE window: created" "3" "$ov_active"
check "overlay over ACTIVE window: is focused" "3" "$(active_window)"

ov_bg=$("${AT[@]}" launch --type=overlay --next-to id:2 --focus-if-active sh -c 'sleep 600')
check "overlay over BACKGROUND window: created" "4" "$ov_bg"
check "overlay over BACKGROUND window: not focused" "3" "$(active_window)"
check "overlay over BACKGROUND window: top of own group" \
  "[{'id': 1, 'windows': [1, 3]}, {'id': 2, 'windows': [2, 4]}]" \
  "$("${AT[@]}" ls | python3 -c 'import json,sys; print(json.load(sys.stdin)[0]["tabs"][0]["groups"])')"

echo
echo "--- location=before must not misplace the active window"
before=$("${AT[@]}" launch --type=window --location=before --focus-if-active sh -c 'sleep 600')
check "insert before: created" "5" "$before"
check "insert before: active window unchanged" "3" "$(active_window)"

echo
echo "--- background tab"
tab_win=$("${AT[@]}" launch --type=tab --focus-if-active sh -c 'sleep 600')
check "background tab: created" "6" "$tab_win"
check "background tab: active tab unchanged" "1" \
  "$("${AT[@]}" ls | python3 -c 'import json,sys; print(next(t["id"] for t in json.load(sys.stdin)[0]["tabs"] if t.get("is_active")))')"
check "background tab: window is active WITHIN its own tab" "True" \
  "$("${AT[@]}" ls | python3 -c 'import json,sys
d=json.load(sys.stdin)
t=[t for t in d[0]["tabs"] if t["id"]==2][0]
print(any(w.get("is_active") for w in t["windows"]))')"

echo
echo "--- OS window focus (the point of the flag)"
now_active=$(xprop -root _NET_ACTIVE_WINDOW | awk '{print $NF}')
now_desktop=$(wmctrl -d | awk '$2=="*"{print $1}')
check "OS active window unchanged by all of the above" "$base_active" "$now_active"
check "current desktop unchanged by all of the above" "$orig_desktop" "$now_desktop"

echo
echo "--- focus-window --dont-activate-os-window"
"${AT[@]}" focus-window --dont-activate-os-window --match id:1 2>/dev/null
check "moves the in-kitty focus" "1" "$(active_window)"
check "without activating the OS window" "$base_active" "$(xprop -root _NET_ACTIVE_WINDOW | awk '{print $NF}')"
"${AT[@]}" focus-window --dont-activate-os-window --match id:3 2>/dev/null

echo
echo "--- control: the default is unchanged, and --keep-focus no longer raises"
plain=$("${AT[@]}" launch --type=window sh -c 'sleep 600')
check "no flag: new window takes focus" "$plain" "$(active_window)"
after_plain=$(xprop -root _NET_ACTIVE_WINDOW | awk '{print $NF}')
check "no flag: does not activate the OS window either" "$base_active" "$after_plain"

# This used to assert the opposite: --keep-focus focused the new window and then
# restored focus, and the restore raised the OS Window. Not focusing it at all is
# the fix, so the OS Window must now be left alone.
keep_before=$(active_window)
"${AT[@]}" launch --type=window --keep-focus sh -c 'sleep 600' >/dev/null
sleep 1
check "--keep-focus does not take the in-kitty focus" "$keep_before" "$(active_window)"
check "--keep-focus no longer raises the OS window" "$base_active" "$(xprop -root _NET_ACTIVE_WINDOW | awk '{print $NF}')"

echo
echo "final: $(state)"
kill $kitty_pid 2>/dev/null
rm -f "$SOCK"
wmctrl -i -a "$orig_active" 2>/dev/null

echo
echo "passed=$pass failed=$fail"
