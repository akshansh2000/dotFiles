#!/bin/sh
# Touchpad on/off for the touchpad key (F21 = XF86TouchpadToggle), shared by
# river (keybindings.conf) and niri (config.kdl.tmpl). 2026-12-16.
#
#   touchpad-toggle.sh [toggle|on|off|status|waybar]     (default: toggle)
#
# `waybar` prints waybar's custom/touchpad JSON: the plain trackpad icon
# (class "on") or the trackpad-lock icon (class "off", red in style.css).
#
# Uses the kernel's per-device `inhibited` switch rather than the compositor:
# 1 = the kernel delivers no events, 0 = normal. That works the same under
# both compositors (niri has no runtime command for it) and needs no config
# reload. Writable by the `input` group through
# ~/.config/system/etc/udev/rules.d/70-touchpad-inhibit.rules. Both of the
# ELAN's input nodes ("...Touchpad" and "...Mouse") are switched together.
# The state resets to on at every boot.
#
# Afterwards it nudges Quickshell (services/Touchpad.qml) and waybar (signal
# 10 = custom/touchpad) to re-read the state: writing to sysfs raises no event
# either could watch.

NAME_PREFIX="ELAN1201:00 04F3:3098 "

nodes() {
	for n in /sys/class/input/input*/name; do
		case $(cat "$n" 2>/dev/null) in
		"$NAME_PREFIX"*) printf '%s\n' "${n%/name}/inhibited" ;;
		esac
	done
}

files=$(nodes)
[ -n "$files" ] || { echo "touchpad-toggle: no ELAN touchpad found" >&2; exit 1; }

# Off if any node is inhibited.
state() {
	for f in $files; do
		[ "$(cat "$f")" = 1 ] && { echo off; return; }
	done
	echo on
}

set_state() {   # $1 = 1 (off) or 0 (on)
	for f in $files; do
		if ! printf '%s\n' "$1" > "$f" 2>/dev/null; then
			echo "touchpad-toggle: can't write $f (is the udev rule installed?)" >&2
			notify-send -u critical "Touchpad" "Can't switch it: the udev rule isn't installed" 2>/dev/null
			exit 1
		fi
	done
	qs ipc call touchpad refresh >/dev/null 2>&1 || true
	pkill -RTMIN+10 -x waybar 2>/dev/null || true
}

case ${1:-toggle} in
toggle) if [ "$(state)" = on ]; then set_state 1; else set_state 0; fi ;;
on)     set_state 0 ;;
off)    set_state 1 ;;
status) state ;;
# Icons: md-trackpad U+F07F8 and md-trackpad-lock U+F0933, written as their
# JSON escapes (UTF-16 surrogate pairs) so no raw private-use glyph sits in
# this file.
waybar) if [ "$(state)" = off ]; then
		printf '%s\n' '{"text": "\udb82\udd33", "tooltip": "Touchpad off (the touchpad key turns it back on)", "class": "off"}'
	else
		printf '%s\n' '{"text": "\udb81\udff8", "tooltip": "Touchpad on", "class": "on"}'
	fi ;;
*)      echo "usage: ${0##*/} [toggle|on|off|status|waybar]" >&2; exit 2 ;;
esac
