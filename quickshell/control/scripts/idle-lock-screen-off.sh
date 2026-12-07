#!/bin/sh
# Control centre, Idle, lock & lid: "Screen off now" (2026-12-07).
# The same one-shot swayidle as river/session-menu.sh's "screen off" (copied
# from its screen_off(), same pid file, so the two replace each other): panels
# and keyboard backlight off after 1 s without input (so the click that asked
# for it doesn't wake it straight back), back at the first input, then it
# kills itself. Read session-menu.sh for the two gotchas this shape avoids
# (swayidle double-forks its commands, so $PPID is useless; swayidle runs the
# resume command when SIGTERMed). A proposed change makes session-menu.sh call
# this instead of keeping its own copy.
#   IDLE_SH=... overrides idle.sh, for tests only.
IDLE="${IDLE_SH:-$HOME/.config/river/idle.sh}"
pidf="${XDG_RUNTIME_DIR:-/tmp}/screen-off.pid"
# Only if that pid is still a swayidle - a stale file's pid may be reused.
old=$(cat "$pidf" 2>/dev/null)
[ -n "$old" ] && [ "$(cat "/proc/$old/comm" 2>/dev/null)" = swayidle ] && kill "$old"
setsid -f sh -c 'echo $$ > "$0"; exec swayidle timeout 1 "$1 off" resume "$1 on; grep -qx $$ $0 && rm -f $0; kill $$"' \
	"$pidf" "$IDLE" >/dev/null 2>&1
