#!/bin/sh
# blur-wallpaper.sh - keep ~/.local/state/wallpaper/current_blur.jpg in step
# with the wallpaper swaybg shows (2026-12-16). The lock screen
# (lock/quickshell/) draws this file, so it never blurs at lock time.
#
# Run by ~/.local/sv/swaybg/run on every (re)start, in the background. Every
# wallpaper change goes through a swaybg restart - the Control centre's
# Display section (a picked image or "Use default"), a hand-edited link, and
# each login - so this one hook covers them all.
#
# The source is resolved exactly like swaybg/run: the `current` link, else
# ~/Pictures/wallpaper.png. A small .src file next to the output records which
# file (path, size, mtime) the blur was made from; when it still matches,
# nothing is redone, and an edited wallpaper gets a new blur. Output is written
# to a temp file and renamed, so the lock screen never reads half an image.
#
# If this hasn't run yet (or ImageMagick failed), the lock screen blurs the
# wallpaper itself - slower to appear, same look - and falls back to the plain
# base colour if even the wallpaper is missing. Locking never depends on it.
set -eu

dir=$HOME/.local/state/wallpaper
src=$dir/current
[ -e "$src" ] || src=$HOME/Pictures/wallpaper.png
out=$dir/current_blur.jpg
stamp=$dir/current_blur.src

[ -e "$src" ] || exit 0
real=$(readlink -f "$src")
want=$(stat -c '%n %s %Y' "$real")
[ -f "$out" ] && [ "$(cat "$stamp" 2>/dev/null || true)" = "$want" ] && exit 0
mkdir -p "$dir"

# 1920 px wide is plenty for a blur at any of these screens' sizes, and keeps
# the file ~80 KB and the job ~0.6 s.
tmp=$out.tmp.$$
trap 'rm -f "$tmp"' EXIT
magick "$real" -resize '1920x1920>' -blur 0x18 -quality 90 "jpg:$tmp"
mv -f "$tmp" "$out"
printf '%s\n' "$want" > "$stamp"
