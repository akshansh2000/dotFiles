#!/bin/sh
# niri session startup (2026-12-15) - run once by `spawn-sh-at-startup` in
# niri/config.kdl. The niri counterpart of the top half of river/init; river
# does not use this file.
#
# Three things, in this order:
#
# 1. D-Bus activation environment. session-wrapper.sh made (or reused) the
#    session bus before niri existed, so the bus cannot know WAYLAND_DISPLAY
#    yet - same reason as in river/init. `niri --session` tries to do this
#    itself, but chained behind `systemctl --user import-environment`, which
#    does not exist on runit, so it never gets there.
#
# 2. Portals from an EARLIER session. The bus outlives a login on purpose
#    (river/dbus-address.sh reuses it), so an xdg-desktop-portal started under
#    river is still running, still holding XDG_CURRENT_DESKTOP=river - and
#    would keep routing screen sharing to the wlr backend, which does not work
#    here. Stopping them is safe: D-Bus starts fresh ones on the next request,
#    with the environment from step 1 (niri-portals.conf -> gnome).
#
# 3. The ~/.local/sv supervisor. river/init starts it; logind does not kill it
#    at logout (KillUserProcesses=no), so after a river session it can still be
#    running with river's environment baked into every service. If its
#    XDG_CURRENT_DESKTOP is not niri, it is stopped (HUP: runsvdir TERMs every
#    runsv, which stops its service, then exits) and started again from here,
#    so the services inherit this session. At login nothing is playing, so
#    restarting pipewire with the rest costs nothing.
#    Session-specific services decide for themselves: wideriver and kanshi
#    stand down while niri runs, waybar picks config-niri.jsonc.
set -u

log() { logger -t niri-startup "$*" 2>/dev/null || true; }

# --- 1. environment ---------------------------------------------------------
. "$HOME/.config/theme/gtk.sh"
export XCURSOR_THEME="$GTK_CURSOR_THEME" XCURSOR_SIZE="$GTK_CURSOR_SIZE"
# flatpak's XDG_DATA_DIRS, for rofi drun in services' children - as river/init.
[ -r /etc/profile.d/flatpak.sh ] && . /etc/profile.d/flatpak.sh

dbus-update-activation-environment WAYLAND_DISPLAY DISPLAY NIRI_SOCKET \
	XDG_CURRENT_DESKTOP XDG_SESSION_TYPE XCURSOR_THEME XCURSOR_SIZE ||
	log "dbus-update-activation-environment failed"

# --- 2. stale portals -------------------------------------------------------
pkill -u "$(id -u)" -f '^/usr/libexec/xdg-desktop-portal(-wlr|-gtk|-gnome)?$' &&
	log "stopped portals from an earlier session"

# --- 3. supervisor ----------------------------------------------------------
sup=$(pgrep -u "$(id -u)" -f "^runsvdir $HOME/.local/sv\$" | head -n1)
if [ -n "$sup" ]; then
	desk=$(tr '\0' '\n' <"/proc/$sup/environ" 2>/dev/null | sed -n 's/^XDG_CURRENT_DESKTOP=//p')
	if [ "$desk" != niri ]; then
		log "runsvdir $sup is from a ${desk:-unknown} session - restarting it"
		kill -HUP "$sup" 2>/dev/null
		# Wait for runsvdir and every runsv under it to finish stopping.
		for _ in $(seq 50); do
			pgrep -u "$(id -u)" -x runsv >/dev/null || kill -0 "$sup" 2>/dev/null || break
			sleep 0.1
		done
		sup=
	fi
fi
if [ -z "$sup" ]; then
	runsvdir "$HOME/.local/sv" >/tmp/runsvdir-user.log 2>&1 &
	log "started runsvdir"
fi
