#!/usr/bin/bash
# Which flag combination actually puts an overlay on a parent in a NON-active tab?
# Splits are already fixed by --match, overlays are not, so isolate the launch call
# from the agent script that builds it.
cd "$(dirname "$0")" || exit 1

KITTY="$HOME/.local/kitty.app/bin/kitty"
SOCK=/tmp/kitty-flag-probe.sock
AT=(kitten @ --to "unix:$SOCK")

orig_active=$(xprop -root _NET_ACTIVE_WINDOW | awk '{print $NF}')

rm -f "$SOCK"
"$KITTY" --config NONE --listen-on "unix:$SOCK" -o allow_remote_control=yes \
  -o enabled_layouts=splits --title FLAG-PROBE sh -c 'sleep 200' >/tmp/kitty-flag-probe.log 2>&1 &
kpid=$!
for _ in $(seq 1 60); do
  [ -S "$SOCK" ] && "${AT[@]}" ls >/dev/null 2>&1 && break
  sleep 0.25
done
"${AT[@]}" launch --type=tab sh -c 'sleep 200' >/dev/null 2>&1
sleep 1

layout() {
  "${AT[@]}" ls 2>/dev/null | python3 -c '
import json, sys
out = []
for osw in json.load(sys.stdin):
    for t in osw["tabs"]:
        out.append("tab%s%s:%s" % (t["id"], "*" if t.get("is_active") else "", t.get("groups")))
print("  ".join(out))'
}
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
newest() {
  "${AT[@]}" ls 2>/dev/null | python3 -c \
    'import json,sys; print(max(w["id"] for o in json.load(sys.stdin) for t in o["tabs"] for w in t["windows"]))'
}

echo "start: $(layout)"
echo "parent window 1 is in tab $(tab_of 1)"
echo

try() {
  local label="$1"; shift
  local before; before=$(newest)
  local out; out=$("${AT[@]}" launch "$@" sh -c 'sleep 200' 2>&1)
  sleep 0.8
  local new; new=$(newest)
  if [ "$new" = "$before" ]; then
    printf '  %-56s NO WINDOW  (%s)\n' "$label" "$out"
  else
    printf '  %-56s -> tab %s\n' "$label" "$(tab_of "$new")"
    "${AT[@]}" close-window --match "id:$new" 2>/dev/null
  fi
  sleep 0.5
}

echo "target: the overlay should land in tab 1 (where window 1 lives)"
try "overlay --next-to only"                       --type=overlay --next-to id:1
try "overlay --match only"                         --type=overlay --match window_id:1
try "overlay --match + --next-to"                  --type=overlay --match window_id:1 --next-to id:1
try "overlay --match + --next-to + --source-window" --type=overlay --match window_id:1 --next-to id:1 --source-window id:1
try "overlay ... + --focus-if-active"              --type=overlay --match window_id:1 --next-to id:1 --source-window id:1 --focus-if-active
try "overlay --match tab id:1"                     --type=overlay --match id:1 --next-to id:1
echo
echo "for contrast, a split (already working):"
try "split  --match + --next-to"                   --location=hsplit --match window_id:1 --next-to id:1

echo
echo "end: $(layout)"
kill $kpid 2>/dev/null
rm -f "$SOCK"
wmctrl -i -a "$orig_active" 2>/dev/null
