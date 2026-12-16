#!/bin/sh
# The one definition of "lock this session" - called by Super+Control+Q (river
# and niri), swayidle's 30-minute timeout, its before-sleep hook, river/lid.sh
# and the Control centre, so the lock looks and behaves the same however it is
# triggered.
#
# History: waylock until 2026-12-16 - it needs wp_single_pixel_buffer_manager_v1,
# which niri 26.04 doesn't offer, so niri never locked (not even before sleep).
# Then swaylock for a few hours, and now a Quickshell lock screen
# (lock/quickshell/shell.qml: blurred wallpaper, clock, a single input line),
# with swaylock kept as the fallback.
#
# How it runs:
#   1. Already locked (our locker or swaylock running)? Return at once - the
#      before-sleep hook and the 30-min timeout both fire on a locked session.
#   2. Start a supervisor (this script with --run, detached with setsid) that
#      runs the locker as its OWN Quickshell instance (`qs -p lock/quickshell`),
#      separate from the bar/OSD one. Exit 0 = correct password; anything else
#      is a crash, and since the session stays locked when a locker dies (the
#      protocol's rule: niri shows a red screen), the supervisor starts it
#      again. After 3 crashes it runs swaylock instead.
#   3. Wait until the locker reports the compositor has confirmed the lock
#      (LOCK_READY file), up to 5 s. That keeps the old -fork-on-lock /
#      --daemonize guarantee: swayidle -w holds sleep until this returns, so
#      the machine never suspends unlocked. If it isn't confirmed in time,
#      kill it and lock with swaylock instead.
#
# Log: $XDG_RUNTIME_DIR/lock.log. Recovery if everything fails: Ctrl+Alt+F2,
# log in, `pkill -f 'qs -p .*lock/quickshell'; pkill swaylock`, then log out.
. "$HOME/.config/theme/colors.sh"
. "$HOME/.config/theme/fonts.sh"

DIR=$HOME/.config/lock
RUN=${XDG_RUNTIME_DIR:-/run/user/$(id -u)}
PIDF=$RUN/lock.pid
READY=$RUN/lock.ready
LOG=$RUN/lock.log
UID_=$(id -u)

log() { printf '%s %s\n' "$(date '+%F %T')" "$*" >> "$LOG"; }

# The wallpaper, resolved like ~/.local/sv/swaybg/run, and its blurred copy
# (lock/blur-wallpaper.sh, run by swaybg). A missing blur is fine: the locker
# blurs the wallpaper itself.
wall=$HOME/.local/state/wallpaper/current
[ -e "$wall" ] || wall=$HOME/Pictures/wallpaper.png
[ -e "$wall" ] && wall=$(readlink -f "$wall") || wall=
blur=$HOME/.local/state/wallpaper/current_blur.jpg
[ -e "$blur" ] || blur=

# Fallback: swaylock, blurred wallpaper (or solid base), ring only while typing.
swaylock_args() {
	img=${blur:-$wall}
	set -- --ignore-empty-password --color "$THEME_BASE"
	[ -n "$img" ] && set -- "$@" --image "$img" --scaling fill
	B=$THEME_BASE
	printf '%s\n' "$@" \
		--indicator-radius 90 --indicator-thickness 8 \
		--inside-color "${B}cc" --inside-clear-color "${B}cc" --inside-ver-color "${B}cc" \
		--inside-wrong-color "${B}cc" --inside-caps-lock-color "${B}cc" \
		--line-color 00000000 --line-clear-color 00000000 --line-ver-color 00000000 \
		--line-wrong-color 00000000 --line-caps-lock-color 00000000 --separator-color 00000000 \
		--ring-color "$THEME_MAUVE" --ring-clear-color "$THEME_SURFACE2" --ring-ver-color "$THEME_BLUE" \
		--ring-wrong-color "$THEME_RED" --ring-caps-lock-color "$THEME_PEACH" \
		--key-hl-color "$THEME_LAVENDER" --caps-lock-key-hl-color "$THEME_LAVENDER" \
		--bs-hl-color "$THEME_PEACH" --caps-lock-bs-hl-color "$THEME_PEACH" \
		--text-color "$THEME_TEXT" --text-clear-color "$THEME_SUBTEXT0" --text-ver-color "$THEME_BLUE" \
		--text-wrong-color "$THEME_RED" --text-caps-lock-color "$THEME_PEACH"
}
run_swaylock() {   # run_swaylock [-f]
	# shellcheck disable=SC2046 # one argument per line, none contain spaces
	IFS='
'
	swaylock "$@" $(swaylock_args)
}

kill_locker() { pkill -u "$UID_" -f "^qs -p $DIR/quickshell" 2>/dev/null; }

# ---- the supervisor (lock.sh --run, detached) ----
if [ "${1:-}" = --run ]; then
	echo $$ > "$PIDF"
	export LOCK_WALLPAPER="$wall" LOCK_BLUR="$blur" LOCK_READY="$READY" FONT_SANS_FAMILY
	for v in BASE TEXT SUBTEXT0 MAUVE RED; do export "THEME_$v"; done
	# Quickshell's own crash handler relaunches a crashed instance (and pops
	# up a crash-report window): this loop does the restarting instead, so
	# there's never a second locker. No live reload while locked either.
	export QS_DISABLE_CRASH_HANDLER=1 QS_DISABLE_FILE_WATCHER=1 QS_NO_RELOAD_POPUP=1
	tries=0
	while :; do
		qs -p "$DIR/quickshell" >> "$LOG" 2>&1
		rc=$?
		[ "$rc" = 0 ] && { log "unlocked"; rm -f "$READY"; break; }
		tries=$((tries + 1))
		log "locker exited with $rc (crash $tries)"
		if [ "$tries" -ge 3 ]; then
			log "falling back to swaylock"
			# -f returns once locked; only then is the lock reported. If
			# swaylock fails too, nothing is reported and lock.sh's own
			# timeout path tries once more and returns an error.
			run_swaylock -f && touch "$READY"
			break
		fi
		sleep 0.3
	done
	# READY stays after a swaylock fallback, so lock.sh still sees it.
	rm -f "$PIDF"
	exit 0
fi

# ---- lock.sh: lock, return once locked ----
if { [ -f "$PIDF" ] && kill -0 "$(cat "$PIDF")" 2>/dev/null; } ||
	pgrep -xu "$UID_" swaylock >/dev/null 2>&1; then
	exit 0
fi

rm -f "$READY"
log "locking"
setsid -f "$0" --run </dev/null >/dev/null 2>&1

i=0
while [ ! -e "$READY" ] && [ "$i" -lt 50 ]; do
	sleep 0.1
	i=$((i + 1))
done
[ -e "$READY" ] && exit 0

log "lock not confirmed in 5 s - swaylock instead"
[ -f "$PIDF" ] && kill "$(cat "$PIDF")" 2>/dev/null
kill_locker
rm -f "$PIDF" "$READY"
run_swaylock -f
