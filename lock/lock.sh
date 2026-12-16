#!/bin/sh
# The one definition of "lock this session" - called by the Super+Control+Q
# keybinding (river and niri), by swayidle's 30-minute timeout, by its
# before-sleep hook, by river/lid.sh and by the Control centre, so the lock
# looks and behaves identically however it is triggered.
#
# swaylock since 2026-12-16, in BOTH river and niri. It was waylock before, and
# that was a deliberate choice (solid colour only, smallest locker). But
# waylock 1.3.0 refuses to start without the wp_single_pixel_buffer_manager_v1
# protocol, and niri 26.04 doesn't offer it: `error: ... not advertised`, exit
# 1, nothing locked. Because every lock path runs this script, niri was
# suspending UNLOCKED (swayidle-sleep waited for a lock that failed at once).
# One locker for both sessions instead of a niri/river branch: lock-on-suspend
# is security-critical, and a river-only path would rarely get exercised now
# that niri is the main session. Moved from ~/.config/waylock/ to
# ~/.config/lock/ the same day, with every caller updated.
#
# Background = the current wallpaper (same lookup as ~/.local/sv/swaybg/run),
# a trial to see how it looks; solid base wherever the image doesn't cover.
# The ring only appears while typing (no --indicator-idle-visible):
#   mauve ring while typing, lavender key flashes, peach on backspace,
#   blue while PAM checks, red on a wrong password, peach with Caps Lock on.
#
# Colours come from colors.sh rather than a generated file: this is already a
# shell script, so it can just read the palette, and apply-theme.sh chmods
# everything it generates to 644 - a generated script would land unexecutable.
#
#   -f / --daemonize          returns only once the session is actually locked,
#                             which is what makes the before-sleep hook
#                             race-free: swayidle holds the sleep inhibitor
#                             until we exit.
#   -e / --ignore-empty-password  a stray Enter on wake is not a failed attempt.
#
# If swaylock ever crashes the session stays locked - that is ext-session-lock
# working as designed (river: blank screen; niri: red screen). Ctrl+Alt+F2,
# log in, `pkill swaylock`, then start this script again from that tty with
# WAYLAND_DISPLAY set, or just log the session out.
. "$HOME/.config/theme/colors.sh"

img=$HOME/.local/state/wallpaper/current
[ -e "$img" ] || img=$HOME/Pictures/wallpaper.png
set --
[ -e "$img" ] && set -- --image "$img" --scaling fill

# Indicator: translucent base inside, transparent lines/separators.
B=$THEME_BASE
exec swaylock \
	--daemonize \
	--ignore-empty-password \
	--color "$B" \
	"$@" \
	--indicator-radius 90 \
	--indicator-thickness 8 \
	--font "sans" \
	--inside-color "${B}cc" --inside-clear-color "${B}cc" \
	--inside-ver-color "${B}cc" --inside-wrong-color "${B}cc" \
	--inside-caps-lock-color "${B}cc" \
	--line-color 00000000 --line-clear-color 00000000 \
	--line-ver-color 00000000 --line-wrong-color 00000000 \
	--line-caps-lock-color 00000000 \
	--separator-color 00000000 \
	--ring-color "$THEME_MAUVE" \
	--ring-clear-color "$THEME_SURFACE2" \
	--ring-ver-color "$THEME_BLUE" \
	--ring-wrong-color "$THEME_RED" \
	--ring-caps-lock-color "$THEME_PEACH" \
	--key-hl-color "$THEME_LAVENDER" \
	--caps-lock-key-hl-color "$THEME_LAVENDER" \
	--bs-hl-color "$THEME_PEACH" \
	--caps-lock-bs-hl-color "$THEME_PEACH" \
	--text-color "$THEME_TEXT" --text-clear-color "$THEME_SUBTEXT0" \
	--text-ver-color "$THEME_BLUE" --text-wrong-color "$THEME_RED" \
	--text-caps-lock-color "$THEME_PEACH" \
	--layout-bg-color 00000000 --layout-border-color 00000000 \
	--layout-text-color "$THEME_TEXT"
