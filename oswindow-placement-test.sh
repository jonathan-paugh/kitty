#!/usr/bin/bash
# Tests --os-window-desktop and --os-window-monitor against a throwaway kitty
# parked on another desktop AND another monitor, which is the situation the
# options exist for. Children are found by a unique title rather than by diffing
# the window list, which picks up unrelated windows.
cd "$(dirname "$0")" || exit 1

KITTY="${KITTY_BIN:-./kitty/launcher/kitty}"
SOCK=/tmp/kitty-placement-test.sock
AT=("${KITTEN_BIN:-./kitty/launcher/kitten}" @ --to "unix:$SOCK")
LOG=/tmp/kitty-placement-test.log

pass=0
fail=0
check() {
  local name="$1" expected="$2" actual="$3"
  if [ "$expected" = "$actual" ]; then
    printf '  \033[32mPASS\033[0m %-46s %s\n' "$name" "$actual"; pass=$((pass + 1))
  else
    printf '  \033[31mFAIL\033[0m %-46s expected=%s actual=%s\n' "$name" "$expected" "$actual"; fail=$((fail + 1))
  fi
}

# The WM sets _NET_WM_DESKTOP shortly AFTER the window is mapped, so a read taken
# the moment it appears in wmctrl -l comes back empty and reads as a failure.
desk_of() {
  local d
  for _ in $(seq 1 20); do
    d=$(xprop -id "$1" _NET_WM_DESKTOP 2>/dev/null | grep -oE '[0-9]+$')
    [ -n "$d" ] && { echo "$d"; return; }
    sleep 0.15
  done
}
current_desktop() { wmctrl -d | awk '$2=="*"{print $1}'; }
monitor_of() {
  local x; x=$(xwininfo -id "$1" 2>/dev/null | awk '/Absolute upper-left X/{print $NF}')
  [ -z "$x" ] && return
  xrandr --listmonitors | tail -n +2 |
    sed -E 's#.*[0-9]+: \+\*?([^ ]+) ([0-9]+)/[0-9]+x[0-9]+/[0-9]+\+([0-9]+)\+[0-9]+.*#\1 \2 \3#' |
    while read -r name w mx; do
      if [ "$x" -ge "$mx" ] && [ "$x" -lt $((mx + w)) ]; then echo "$name"; return; fi
    done
}

# Advisory: the user may switch desktops by hand while this runs, so a change
# here is not necessarily the launch's doing.
report_drag() {
  local before="$1" now; now=$(current_desktop)
  if [ "$before" = "$now" ]; then
    printf '  \033[32mINFO\033[0m %-46s still on %s\n' "user was not dragged along" "$now"
  else
    printf '  \033[33mNOTE\033[0m %-46s %s -> %s (you may have switched)\n' "current desktop changed" "$before" "$now"
  fi
}

child_n=0
close_child() {
  [ -z "$1" ] || [ "$1" = "NO-WINDOW-FOUND" ] && return
  wmctrl -i -c "$1"
  for _ in $(seq 1 20); do
    xwininfo -id "$1" >/dev/null 2>&1 || return
    sleep 0.15
  done
}

reset_state() {  # put the parent back where the test needs it, and the user back home
  wmctrl -i -r "$parent_xid" -t "$parent_target"
  wmctrl -i -r "$parent_xid" -e "0,$((far_x + 100)),200,800,600"
  sleep 0.4
  wmctrl -s "$user_desktop" >/dev/null 2>&1
  sleep 0.8
}

# The marker must be unique per call. A counter cannot be: this runs inside $( ),
# so an increment never escapes the subshell and every child would share a title,
# letting a not-yet-closed earlier child be matched instead of the new one.
launch_child() {  # $@ = extra launch args; echoes the new window's X id
  local marker="PLACEMENT-CHILD-$$-${RANDOM}${RANDOM}"
  "${AT[@]}" launch --type=os-window --os-window-title "$marker" "$@" sh -c 'sleep 120' >/dev/null 2>&1
  for _ in $(seq 1 20); do
    local xid; xid=$(wmctrl -l | awk -v m="$marker" '$0 ~ m {print $1; exit}')
    [ -n "$xid" ] && { echo "$xid"; return; }
    sleep 0.25
  done
  echo "NO-WINDOW-FOUND"
}

orig_active=$(xprop -root _NET_ACTIVE_WINDOW | awk '{print $NF}')
num_desktops=$(wmctrl -d | wc -l)

rm -f "$SOCK" "$LOG"
"$KITTY" --config NONE --listen-on "unix:$SOCK" -o allow_remote_control=yes \
  --title PLACEMENT-PARENT sh -c 'sleep 300' >"$LOG" 2>&1 &
kitty_pid=$!
for _ in $(seq 1 60); do
  [ -S "$SOCK" ] && "${AT[@]}" ls >/dev/null 2>&1 && break
  sleep 0.25
done
if ! "${AT[@]}" ls >/dev/null 2>&1; then
  echo "parent kitty failed to start"; cat "$LOG"; kill $kitty_pid 2>/dev/null; exit 1
fi

parent_xid=$(wmctrl -l | awk '/PLACEMENT-PARENT/{print $1; exit}')

# Park the parent on a different desktop AND the furthest-right monitor, so it
# differs from the user on both axes and neither can pass by coincidence.
read -r far_name far_x < <(
  xrandr --listmonitors | tail -n +2 |
  sed -E 's#.*[0-9]+: \+\*?([^ ]+) [0-9]+/[0-9]+x[0-9]+/[0-9]+\+([0-9]+)\+[0-9]+.*#\1 \2#' | sort -k2 -n | tail -1
)
here=$(current_desktop)
parent_target=$(( (here + 1) % num_desktops ))
wmctrl -i -r "$parent_xid" -t "$parent_target"
wmctrl -i -r "$parent_xid" -e "0,$((far_x + 100)),200,800,600"
sleep 0.8

# Return the user, then take the baseline AFTER everything has settled. Taking it
# before means comparing against a desktop the user is no longer on.
wmctrl -s "$here" >/dev/null 2>&1
sleep 1.2
user_desktop=$(current_desktop)
parent_desk=$(desk_of "$parent_xid")
parent_mon=$(monitor_of "$parent_xid")

echo "parent kitty: desktop=$parent_desk monitor=$parent_mon"
echo "user:         desktop=$user_desktop"
if [ "$parent_desk" = "$user_desktop" ]; then
  echo "SETUP FAILED: parent and user are on the same desktop, nothing to distinguish"
  kill $kitty_pid 2>/dev/null; exit 1
fi
echo

echo "--- control: no placement options (today's behaviour must be unchanged)"
reset_state
child=$(launch_child)
control_mon=$(monitor_of "$child")
check "lands on the user's desktop, as before" "$user_desktop" "$(desk_of "$child")"
if [ "$control_mon" = "$parent_mon" ]; then
  printf '  \033[33mNOTE\033[0m the WM already defaults to %s, so the monitor test below proves nothing\n' "$parent_mon"
else
  printf '  \033[32mINFO\033[0m default monitor is %s, so following %s is a real change\n' "$control_mon" "$parent_mon"
fi
close_child "$child"

echo
echo "--- --os-window-desktop source"
reset_state
child=$(launch_child --source-window id:1 --os-window-desktop source)
check "follows the parent's desktop" "$parent_desk" "$(desk_of "$child")"
report_drag "$user_desktop"
close_child "$child"

echo
echo "--- --os-window-desktop <number>"
reset_state
child=$(launch_child --os-window-desktop "$parent_target")
check "honours an explicit desktop number" "$parent_target" "$(desk_of "$child")"
close_child "$child"

echo
echo "--- --os-window-monitor source"
reset_state
child=$(launch_child --source-window id:1 --os-window-monitor source)
check "follows the parent's monitor" "$parent_mon" "$(monitor_of "$child")"
close_child "$child"

echo
echo "--- placed on another desktop WITHOUT --focus-if-active (should drag the user)"
reset_state
child=$(launch_child --source-window id:1 --os-window-desktop source)
check "child is on the parent's desktop" "$parent_desk" "$(desk_of "$child")"
sleep 3
check "and the user gets dragged there, as expected" "$parent_desk" "$(current_desktop)"
close_child "$child"

echo
echo "--- both together (what the agent commands want)"
reset_state
child=$(launch_child --source-window id:1 --os-window-desktop source --os-window-monitor source --focus-if-active)
check "desktop follows the parent" "$parent_desk" "$(desk_of "$child")"
check "monitor follows the parent" "$parent_mon" "$(monitor_of "$child")"
sleep 3
check "user stays put (the whole point)" "$user_desktop" "$(current_desktop)"
close_child "$child"

kill $kitty_pid 2>/dev/null
rm -f "$SOCK"
wmctrl -s "$user_desktop" >/dev/null 2>&1
wmctrl -i -a "$orig_active" 2>/dev/null

echo
echo "passed=$pass failed=$fail"
