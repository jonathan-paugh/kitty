#!/usr/bin/bash
# The corrected focus model:
#
#                        source focused        source NOT focused
#   --focus-if-active    focus the new thing   do not focus, do not raise
#   --dont-take-focus    never focus           never focus
#   ...except an overlay, where --dont-take-focus follows the --focus-if-active row,
#      because an unfocused overlay hides the window the focus would sit on.
#
# Runs every cell against a throwaway kitty, once with that kitty focused and once
# with it in the background.
cd "$(dirname "$0")" || exit 1

KITTY="${KITTY_BIN:-./kitty/launcher/kitty}"
SOCK=/tmp/kitty-focus-semantics.sock
AT=("${KITTEN_BIN:-./kitty/launcher/kitten}" @ --to "unix:$SOCK")

pass=0
fail=0
check() {
  local name="$1" expected="$2" actual="$3"
  if [ "$expected" = "$actual" ]; then
    printf '  \033[32mPASS\033[0m %-52s %s\n' "$name" "$actual"; pass=$((pass + 1))
  else
    printf '  \033[31mFAIL\033[0m %-52s expected=%s actual=%s\n' "$name" "$expected" "$actual"; fail=$((fail + 1))
  fi
}

active_window() {
  "${AT[@]}" ls 2>/dev/null | python3 -c '
import json, sys
for osw in json.load(sys.stdin):
    for t in osw["tabs"]:
        if t.get("is_active"):
            for w in t["windows"]:
                if w.get("is_active"):
                    print(w["id"]); raise SystemExit
print("none")'
}

# wmctrl zero-pads window ids and xprop does not, so compare normalised hex.
normhex() { printf '0x%x' "$1" 2>/dev/null; }
os_active() { normhex "$(xprop -root _NET_ACTIVE_WINDOW | awk '{print $NF}')"; }

orig_active=$(os_active)

rm -f "$SOCK"
"$KITTY" --config NONE --listen-on "unix:$SOCK" -o allow_remote_control=yes \
  -o enabled_layouts=splits --title FOCUS-SEMANTICS sh -c 'sleep 400' >/tmp/kitty-focus-sem.log 2>&1 &
kitty_pid=$!
for _ in $(seq 1 60); do
  [ -S "$SOCK" ] && "${AT[@]}" ls >/dev/null 2>&1 && break
  sleep 0.25
done
if ! "${AT[@]}" ls >/dev/null 2>&1; then
  echo "dev kitty failed to start"; cat /tmp/kitty-focus-sem.log; kill $kitty_pid 2>/dev/null; exit 1
fi
parent_xid_raw=$(wmctrl -l | awk '/FOCUS-SEMANTICS/{print $1; exit}')
parent_xid=$(normhex "$parent_xid_raw")

# Every case starts from exactly one window, so "did the new window take focus"
# is unambiguous. Closing back to window 1 keeps the ids predictable.
reset_to_single_window() {
  "${AT[@]}" ls 2>/dev/null | python3 -c '
import json, sys
for osw in json.load(sys.stdin):
    for t in osw["tabs"]:
        for w in t["windows"]:
            if w["id"] != 1:
                print(w["id"])' | while read -r wid; do
    "${AT[@]}" close-window --match "id:$wid" 2>/dev/null
  done
  sleep 0.6
}

focus_parent() { wmctrl -i -a "$parent_xid_raw"; sleep 1.2; }
unfocus_parent() { wmctrl -i -a "$orig_active"; sleep 1.2; }

# $1 = focus|nofocus (what should end up active), $2 = label, rest = launch flags.
# Window ids increment monotonically and are never reused, so the expected id has to
# come from the launch itself rather than being hardcoded.
case_run() {
  local mode="$1" label="$2"; shift 2
  reset_to_single_window
  local new_id; new_id=$("${AT[@]}" launch "$@" sh -c 'sleep 200' 2>/dev/null)
  sleep 1.2
  local active; active=$(active_window)
  if [ "$mode" = focus ]; then
    check "$label" "$new_id" "$active"
  else
    check "$label" "1" "$active"
  fi
}

echo "=== A. source window IS focused ==="
focus_parent
if [ "$(os_active)" != "$parent_xid" ]; then
  echo "  SETUP FAILED: could not focus the probe kitty (got $(os_active), wanted $parent_xid)"
  kill $kitty_pid 2>/dev/null; exit 1
fi
case_run focus   "default: split takes focus (unchanged)"            --type=window --location=hsplit
focus_parent
case_run focus   "--focus-if-active: split takes focus"              --type=window --location=hsplit --focus-if-active
focus_parent
case_run nofocus "--dont-take-focus: split does NOT take focus"      --type=window --location=hsplit --dont-take-focus
focus_parent
case_run focus   "--focus-if-active: overlay takes focus"            --type=overlay --next-to id:1 --focus-if-active
focus_parent
case_run focus   "--dont-take-focus: overlay DOES focus (exception)" --type=overlay --next-to id:1 --dont-take-focus

echo
echo "=== B. source window is NOT focused ==="
reset_to_single_window
unfocus_parent
base_os=$(os_active)
if [ "$base_os" = "$parent_xid" ]; then
  echo "  SETUP FAILED: probe kitty is still focused"
  kill $kitty_pid 2>/dev/null; exit 1
fi
case_run nofocus "--focus-if-active: split does NOT take focus"      --type=window --location=hsplit --focus-if-active
check "  and the OS window was not raised" "$base_os" "$(os_active)"
unfocus_parent
# An overlay covers the window it is created over, so it must become that tab's
# active window even in a background kitty: otherwise the focus sits on a window
# hidden behind it. What must NOT happen is the OS window being raised.
case_run focus   "--focus-if-active: overlay is active in its bg tab"  --type=overlay --next-to id:1 --focus-if-active
check "  and the OS window was not raised" "$base_os" "$(os_active)"
unfocus_parent
case_run nofocus "--dont-take-focus: split does NOT take focus"      --type=window --location=hsplit --dont-take-focus
check "  and the OS window was not raised" "$base_os" "$(os_active)"
unfocus_parent
case_run focus   "--dont-take-focus: overlay is active in its bg tab"  --type=overlay --next-to id:1 --dont-take-focus
check "  and the OS window was not raised" "$base_os" "$(os_active)"

# The real "does it steal" case for overlays: one created over a window that is NOT
# the tab's active window must leave the active window alone.
unfocus_parent
reset_to_single_window
bg_win=$("${AT[@]}" launch --type=window --location=hsplit --dont-take-focus sh -c 'sleep 200' 2>/dev/null)
sleep 0.8
before_active=$(active_window)
"${AT[@]}" launch --type=overlay --next-to "id:$bg_win" --dont-take-focus sh -c 'sleep 200' >/dev/null 2>&1
sleep 1.2
check "overlay over a NON-active window leaves focus alone" "$before_active" "$(active_window)"
check "  and the OS window was not raised" "$base_os" "$(os_active)"

echo
echo "=== C. default behaviour must be unchanged ==="
unfocus_parent
case_run focus   "no flags: new window is focused in kitty"          --type=window --location=hsplit
check "  and it still does not raise the OS window" "$base_os" "$(os_active)"

reset_to_single_window
kill $kitty_pid 2>/dev/null
rm -f "$SOCK"
wmctrl -i -a "$orig_active" 2>/dev/null

echo
echo "passed=$pass failed=$fail"
