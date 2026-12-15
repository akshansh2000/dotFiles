#!/bin/sh
# stash.sh hide|unhide|count - niri's version of river's hide/unhide
# (river/hide.sh, river/unhide.sh), 2026-12-15. Super+Y hides the focused
# window, Super+Shift+Y brings back the most recently hidden one; waybar's
# custom/hidden polls `count`. Same keys under river.
#
# niri has no minimise, so hidden windows live on a workspace named "stash".
# It is NOT declared in config.kdl: declared named workspaces always sit at the
# top of a monitor's stack and would push 1-9 down by one. Instead the first
# hide moves the window onto the trailing empty workspace (the bottom of the
# focused monitor's stack - niri always keeps one) and names it "stash" with
# set-workspace-name; later hides add to it. When the last window comes back,
# the name is dropped and niri cleans the empty workspace up as usual. The
# stash therefore shows up as the last button in waybar while it holds
# anything, labelled "stash".
#
# Order: a LIFO list of window ids in $XDG_RUNTIME_DIR/niri-stash, so unhide
# returns the last one hidden. Ids no longer on the stash (closed, or moved
# off by hand) are skipped; if the list is lost, the highest id goes first.
#
# Runs from niri bindings (NIRI_SOCKET set) and from waybar, whose environment
# may predate the session - so the socket is looked up if it is missing.
set -eu

RUN=${XDG_RUNTIME_DIR:-/run/user/$(id -u)}
STATE="$RUN/niri-stash"
NAME=stash

if [ -z "${NIRI_SOCKET:-}" ] || [ ! -S "$NIRI_SOCKET" ]; then
	NIRI_SOCKET=$(ls -t "$RUN"/niri.*.sock 2>/dev/null | head -n1)
	export NIRI_SOCKET
fi

act() { niri msg action "$@"; }
stash_id() { niri msg -j workspaces | jq -r --arg n "$NAME" '.[] | select(.name == $n) | .id' | head -n1; }
stash_windows() {   # ids of windows on the stash, one per line
	niri msg -j windows | jq -r --argjson ws "$1" '.[] | select(.workspace_id == $ws) | .id'
}

case "${1:-}" in
hide)
	wid=$(niri msg -j focused-window | jq -r '.id // empty')
	[ -n "$wid" ] || exit 0
	if [ -n "$(stash_id)" ]; then
		act move-window-to-workspace --window-id "$wid" --focus false "$NAME"
	else
		# The focused monitor's last workspace is its always-empty trailing one.
		last=$(niri msg -j workspaces | jq -r '
			(map(select(.is_focused)) | .[0].output) as $o
			| map(select(.output == $o)) | max_by(.idx) | .idx')
		act move-window-to-workspace --window-id "$wid" --focus false "$last"
		act set-workspace-name --workspace "$last" "$NAME"
	fi
	echo "$wid" >>"$STATE"
	;;
unhide)
	ws=$(stash_id)
	[ -n "$ws" ] || exit 0
	on=$(stash_windows "$ws")
	[ -n "$on" ] || { act unset-workspace-name "$NAME"; exit 0; }
	wid=
	if [ -f "$STATE" ]; then
		for id in $(tac "$STATE"); do
			if printf '%s\n' "$on" | grep -qx "$id"; then wid=$id; break; fi
		done
	fi
	[ -n "$wid" ] || wid=$(printf '%s\n' "$on" | sort -n | tail -n1)
	here=$(niri msg -j workspaces | jq -r '.[] | select(.is_focused) | .idx')
	act move-window-to-workspace --window-id "$wid" --focus true "$here"
	act focus-window --id "$wid"
	# Drop it (and anything stale) from the list.
	if [ -f "$STATE" ]; then
		grep -vx "$wid" "$STATE" >"$STATE.tmp" || true
		mv -f "$STATE.tmp" "$STATE"
	fi
	[ -n "$(stash_windows "$ws")" ] || act unset-workspace-name "$NAME"
	;;
count)
	# waybar custom/hidden: empty text hides the module, as in river-state.
	#  (eye-slash) stays a JSON escape - never a raw Private-Use glyph.
	ws=$(stash_id 2>/dev/null || true)
	n=0
	[ -z "$ws" ] || n=$(stash_windows "$ws" | grep -c . || true)
	if [ "$n" -eq 0 ]; then
		echo '{"text":"","class":"hidden"}'
	else
		s=s; [ "$n" -eq 1 ] && s=
		printf '{"text":"\\uf070 %s","tooltip":"%s hidden window%s - click or Super+Shift+Y brings back the last one","class":"hidden"}\n' "$n" "$n" "$s"
	fi
	;;
*)
	echo "usage: ${0##*/} hide|unhide|count" >&2
	exit 2
	;;
esac
