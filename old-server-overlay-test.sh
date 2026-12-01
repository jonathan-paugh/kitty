#!/usr/bin/bash
# Regression test for the reported bug: `agent overlay run` against a kitty OLDER
# than the installed binary produced no visible overlay and stole focus to the
# parent terminal. Runs the real agent command against a throwaway kitty started
# from the pre-fix bundle, then against the current one.
cd "$(dirname "$0")" || exit 1

pass=0
fail=0
check() {
  local name="$1" expected="$2" actual="$3"
  if [ "$expected" = "$actual" ]; then
    printf '    \033[32mPASS\033[0m %-44s %s\n' "$name" "$actual"; pass=$((pass + 1))
  else
    printf '    \033[31mFAIL\033[0m %-44s expected=%s actual=%s\n' "$name" "$expected" "$actual"; fail=$((fail + 1))
  fi
}

normhex() { printf '0x%x' "$1" 2>/dev/null; }
os_active() { normhex "$(xprop -root _NET_ACTIVE_WINDOW | awk '{print $NF}')"; }

orig_active_raw=$(xprop -root _NET_ACTIVE_WINDOW | awk '{print $NF}')
orig_active=$(normhex "$orig_active_raw")

run_against() {   # $1 = label, $2 = bundle root
  local label="$1" bundle="$2"
  local sock=/tmp/kitty-oldserver-test.sock
  echo "  --- $label  ($bundle)"
  if [ ! -x "$bundle/bin/kitty" ]; then
    echo "    SKIP: no such bundle"; return
  fi

  rm -f "$sock"
  "$bundle/bin/kitty" --config NONE --listen-on "unix:$sock" -o allow_remote_control=yes \
    --title OLDSERVER-TEST sh -c 'sleep 200' >/tmp/kitty-oldserver.log 2>&1 &
  local kpid=$!
  local i
  for i in $(seq 1 60); do
    [ -S "$sock" ] && kitten @ --to "unix:$sock" ls >/dev/null 2>&1 && break
    sleep 0.25
  done
  if ! kitten @ --to "unix:$sock" ls >/dev/null 2>&1; then
    echo "    SKIP: instance did not start"; kill $kpid 2>/dev/null; return
  fi

  # The bug only shows when the target kitty is NOT the focused application.
  wmctrl -i -a "$orig_active_raw" 2>/dev/null
  sleep 1.5
  local base_os; base_os=$(os_active)

  # Run the REAL agent command, exactly as a session would.
  KITTY_LISTEN_ON="unix:$sock" KITTY_WINDOW_ID=1 \
    agent overlay run --auto-exit -- sh -c 'sleep 6' >/dev/null 2>&1 &
  local job=$!
  sleep 3

  # Is the overlay actually on top of its parent's group, i.e. visible?
  local top; top=$(kitten @ --to "unix:$sock" ls 2>/dev/null | python3 -c '
import json, sys
for osw in json.load(sys.stdin):
    for t in osw["tabs"]:
        for g in t.get("groups", []):
            if 1 in g["windows"]:
                print(g["windows"][-1]); raise SystemExit
print("none")')
  local n_windows; n_windows=$(kitten @ --to "unix:$sock" ls 2>/dev/null | python3 -c \
    'import json,sys; print(len([w for o in json.load(sys.stdin) for t in o["tabs"] for w in t["windows"]]))')

  check "overlay window exists" "2" "$n_windows"
  check "overlay is visible (top of parent group)" "2" "$top"
  check "did not steal focus to the parent terminal" "$base_os" "$(os_active)"

  wait $job 2>/dev/null
  kill $kpid 2>/dev/null
  rm -f "$sock"
  sleep 0.5
}

echo "=== the reported case: a kitty older than the installed binary ==="
run_against "pre-fix bundle" "$HOME/.local/kitty.app-prefocusflag"
echo
echo "=== and the current bundle, which must stay correct ==="
run_against "installed bundle" "$HOME/.local/kitty.app"

wmctrl -i -a "$orig_active_raw" 2>/dev/null
echo
echo "passed=$pass failed=$fail"
