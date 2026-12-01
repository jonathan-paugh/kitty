#!/usr/bin/bash
# Reported bug: an overlay opened by a background session appeared over whatever
# window the user was looking at, not over the window that spawned it.
#
# Reproduced by putting the parent in tab 1 and making tab 2 the active one, which
# is what makes kitty discard --next-to (the parent is not in the target tab, and the
# target tab defaults to the active one).
cd "$(dirname "$0")" || exit 1

KITTY="${KITTY_BIN:-$HOME/.local/kitty.app/bin/kitty}"
SOCK=/tmp/kitty-parent-tab.sock
AT=(kitten @ --to "unix:$SOCK")

pass=0
fail=0
check() {
  local name="$1" expected="$2" actual="$3"
  if [ "$expected" = "$actual" ]; then
    printf '  \033[32mPASS\033[0m %-50s %s\n' "$name" "$actual"; pass=$((pass + 1))
  else
    printf '  \033[31mFAIL\033[0m %-50s expected=%s actual=%s\n' "$name" "$expected" "$actual"; fail=$((fail + 1))
  fi
}

# Which tab is a given window in?
tab_of() {
  "${AT[@]}" ls 2>/dev/null | python3 -c "
import json, sys
for osw in json.load(sys.stdin):
    for t in osw['tabs']:
        for w in t['windows']:
            if w['id'] == $1:
                print(t['id']); raise SystemExit
print('none')"
}
active_tab() {
  "${AT[@]}" ls 2>/dev/null | python3 -c \
    'import json,sys; print(next((t["id"] for o in json.load(sys.stdin) for t in o["tabs"] if t.get("is_active")), "none"))'
}
newest_window() {
  "${AT[@]}" ls 2>/dev/null | python3 -c \
    'import json,sys; print(max(w["id"] for o in json.load(sys.stdin) for t in o["tabs"] for w in t["windows"]))'
}
# An overlay joins its parent's GROUP, so identify it that way. "Highest window id"
# is not the overlay: the overlay's interactive shell opens a status bar moments
# later, which then wears the highest id and gets measured instead.
overlay_over() {   # $1 = parent window id; echoes "<tab>:<overlay id>" or "none"
  "${AT[@]}" ls 2>/dev/null | python3 -c "
import json, sys
for osw in json.load(sys.stdin):
    for t in osw['tabs']:
        for g in t.get('groups', []):
            if $1 in g['windows'] and len(g['windows']) > 1:
                others = [w for w in g['windows'] if w != $1]
                print('%s:%s' % (t['id'], others[-1])); raise SystemExit
print('none')"
}

orig_active=$(xprop -root _NET_ACTIVE_WINDOW | awk '{print $NF}')

rm -f "$SOCK"
"$KITTY" --config NONE --listen-on "unix:$SOCK" -o allow_remote_control=yes \
  -o enabled_layouts=splits --title PARENT-TAB-TEST sh -c 'sleep 300' >/tmp/kitty-parent-tab.log 2>&1 &
kitty_pid=$!
for _ in $(seq 1 60); do
  [ -S "$SOCK" ] && "${AT[@]}" ls >/dev/null 2>&1 && break
  sleep 0.25
done
if ! "${AT[@]}" ls >/dev/null 2>&1; then
  echo "probe kitty failed to start"; cat /tmp/kitty-parent-tab.log; kill $kitty_pid 2>/dev/null; exit 1
fi

# Window 1 lives in tab 1. Make a second tab and leave it active, so the parent is
# NOT in the active tab. That is the whole point of the reproduction.
"${AT[@]}" launch --type=tab sh -c 'sleep 300' >/dev/null 2>&1
sleep 1
parent_tab=$(tab_of 1)
echo "parent window 1 is in tab $parent_tab; active tab is $(active_tab)"
if [ "$(active_tab)" = "$parent_tab" ]; then
  echo "SETUP FAILED: the new tab did not become active, nothing to reproduce"
  kill $kitty_pid 2>/dev/null; exit 1
fi
echo

echo "--- the old behaviour, for contrast: --next-to WITHOUT --match"
"${AT[@]}" launch --type=overlay --next-to id:1 sh -c 'sleep 300' >/dev/null 2>&1
sleep 1
raw_ov=$(newest_window)
raw_tab=$(tab_of "$raw_ov")
if [ "$raw_tab" = "$parent_tab" ]; then
  printf '  \033[33mNOTE\033[0m unmatched --next-to landed in the parent tab anyway (%s)\n' "$raw_tab"
else
  printf '  \033[32mINFO\033[0m unmatched --next-to landed in tab %s, not the parent tab %s: bug reproduced\n' "$raw_tab" "$parent_tab"
fi
"${AT[@]}" close-window --match "id:$raw_ov" 2>/dev/null
sleep 0.6

echo
echo "--- agent overlay run, with the fix"
active_before=$(active_tab)
KITTY_LISTEN_ON="unix:$SOCK" KITTY_WINDOW_ID=1 \
  agent overlay run --auto-exit -- sh -c 'sleep 5' >/dev/null 2>&1 &
job=$!
sleep 2.5
found=$(overlay_over 1)
check "overlay attached to the parent's group" "yes" "$([ "$found" != "none" ] && echo yes || echo no)"
check "overlay landed in the PARENT's tab" "$parent_tab" "${found%%:*}"
check "the active tab was not switched" "$active_before" "$(active_tab)"
wait $job 2>/dev/null
sleep 0.6

echo
echo "--- agent split open, with the fix"
split_id=$(KITTY_LISTEN_ON="unix:$SOCK" KITTY_WINDOW_ID=1 \
  agent split open --location hsplit -- sh -c 'sleep 300' 2>/dev/null | tail -1)
sleep 1
check "split landed in the PARENT's tab" "$parent_tab" "$(tab_of "$split_id")"

echo
echo "--- every window in the probe instance ended up in a sane tab"
stray=$("${AT[@]}" ls 2>/dev/null | python3 -c "
import json, sys
bad = []
for osw in json.load(sys.stdin):
    for t in osw['tabs']:
        if t['id'] != $parent_tab:
            for w in t['windows']:
                if w['id'] != 2:
                    bad.append('%s(tab%s)' % (w['id'], t['id']))
print(','.join(bad) if bad else 'none')")
check "nothing leaked into the other tab" "none" "$stray"

kill $kitty_pid 2>/dev/null
rm -f "$SOCK"
wmctrl -i -a "$orig_active" 2>/dev/null

echo
echo "passed=$pass failed=$fail"
