#!/bin/sh
# Idle-ladder actions, driven by ~/.local/sv/swayidle. Split out of the service
# so the ladder stays readable there and the save/restore logic lives in one
# place:
#
#   dim   / undim   5 min   screen backlight down, then back
#   off   / on      10 min  screen AND keyboard backlight off, then back
#   lid-off / lid-on        internal panel + keyboard backlight only, for
#                           river/lid.sh (lid closed on AC, or docked)
#
# `on` respects a CLOSED lid (2026-10-09): it turns every output on, then the
# internal panel back off and leaves the keyboard dark. Without that, an idle
# resume while docked (external keyboard/mouse) lit up the panel inside the lid.
#
# Both halves save the current value into a state file and restore from it,
# rather than restoring to a fixed level - so whatever you had set is what you
# get back.
#
# The guard matters: each save is skipped if a state file already exists. Without
# it, a second `dim` before an `undim` would record the *dimmed* value as the
# level to return to, and the real brightness would be gone.
#
# Screen brightness deliberately uses `brillo -G`/`-S` and our own state file,
# NOT `brillo -O`/`-I`. Those two share one cache with the boot-time restore in
# river/init, and writing a dimmed value there would persist it across reboots.
set -eu

STATE_DIR=${XDG_RUNTIME_DIR:-$HOME/.cache}
SCREEN_STATE="$STATE_DIR/idle-screen-brightness"
KBD_STATE="$STATE_DIR/idle-kbd-backlight"
KBD="$HOME/.config/river/kbd-backlight"

DIM_LEVEL=10   # percent

# The built-in panel: whatever eDP-* output wlopm reports (eDP-1 here).
internal() { wlopm 2>/dev/null | awk '$1 ~ /^eDP/ { print $1; exit }'; }

# Under niri (2026-12-15) there is no wlopm: niri does not implement
# wlr-output-power-management. All-outputs off/on go through niri's own
# actions instead, and the lid's panel-only off/on is skipped - niri turns the
# internal panel off by itself while the lid is closed. Under river nothing
# here changes. "niri session" = niri running and river not (a nested test
# niri inside river does not count); NIRI_SOCKET is looked up because this
# runs from swayidle, whose environment may predate the session.
niri_session() {
	pgrep -xu "$(id -u)" niri >/dev/null 2>&1 && ! pgrep -xu "$(id -u)" river >/dev/null 2>&1
}
niri_msg() {
	NIRI_SOCKET=$(ls -t "${XDG_RUNTIME_DIR:-/run/user/$(id -u)}"/niri.*.sock 2>/dev/null | head -n1) \
		niri msg "$@"
}
outputs() {   # outputs on|off - every output
	if niri_session; then niri_msg action "power-$1-monitors"
	else wlopm "--$1" '*'; fi
}
panel() {     # panel on|off - the internal panel only
	niri_session && return 0
	# `|| true`: as a function call this is subject to set -e, which the
	# old inline `[ -n "$p" ] && wlopm ...` lines were not.
	p=$(internal); [ -z "$p" ] || wlopm "--$1" "$p" || true
}
lid_closed() { grep -qs closed /proc/acpi/button/lid/*/state; }

case "${1:-}" in
dim)
	[ -f "$SCREEN_STATE" ] || brillo -G > "$SCREEN_STATE"
	brillo -S "$DIM_LEVEL" -u 300000
	;;
undim)
	if [ -f "$SCREEN_STATE" ]; then
		brillo -S "$(cat "$SCREEN_STATE")" -u 300000
		rm -f "$SCREEN_STATE"
	fi
	;;
off)
	# Keyboard first: turning the panel off last means the keyboard going dark
	# is not visible as a separate step.
	[ -f "$KBD_STATE" ] || "$KBD" get > "$KBD_STATE" 2>/dev/null || true
	"$KBD" set 0 >/dev/null 2>&1 || true
	outputs off
	;;
on)
	outputs on
	if lid_closed; then
		panel off
		exit 0   # keyboard stays dark under the lid; lid-on restores it
	fi
	if [ -f "$KBD_STATE" ]; then
		"$KBD" set "$(cat "$KBD_STATE")" >/dev/null 2>&1 || true
		rm -f "$KBD_STATE"
	fi
	;;
lid-off)
	[ -f "$KBD_STATE" ] || "$KBD" get > "$KBD_STATE" 2>/dev/null || true
	"$KBD" set 0 >/dev/null 2>&1 || true
	panel off
	;;
lid-on)
	panel on
	if [ -f "$KBD_STATE" ]; then
		"$KBD" set "$(cat "$KBD_STATE")" >/dev/null 2>&1 || true
		rm -f "$KBD_STATE"
	fi
	;;
kbd-restore)
	# The ASUS firmware brings the keyboard backlight back at FULL after a
	# resume, regardless of what it was before suspending (observed
	# 2026-09-18: level 1 going in, level 3 coming out). The driver's "get" is
	# only ever a cached value, so nothing restores it on its own - same reason
	# /etc/rc.local has to set a level at boot. kbd-backlight's state file still
	# holds the real level, so re-applying it is the whole fix.
	"$KBD" set "$("$KBD" get)" >/dev/null 2>&1 || true
	;;
*)
	echo "usage: $(basename "$0") {dim|undim|off|on|lid-off|lid-on|kbd-restore}" >&2
	exit 2
	;;
esac
