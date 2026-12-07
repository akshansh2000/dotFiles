#!/bin/sh
# Follow a log live in a terminal (Control centre, 2026-12-03): the "Follow"
# button in Login & logs and "Log" in Services. A foot window via
# river/term.sh, the same way open-path.sh opens things; close it to stop.
#   text log     tail -F (follows across svlogd's rotation of `current`)
#   --qslog      Quickshell's binary log.qslog, through `quickshell log -f`
#   --grep RE    only matching lines (grep -E); with several files, each is
#                followed (a system service's lines are in more than one)
#   usage: login-logs-follow.sh [--grep RE] [--qslog] PATH...
term=$HOME/.config/river/term.sh
re=
qslog=no
while [ $# -gt 0 ]; do
	case $1 in
	--grep) re=$2; shift 2 ;;
	--qslog) qslog=yes; shift ;;
	--) shift; break ;;
	*) break ;;
	esac
done
if [ $# -eq 0 ]; then
	echo "login-logs-follow: usage: login-logs-follow.sh [--grep RE] [--qslog] PATH..." >&2
	exit 2
fi

title="log: $*${re:+ | grep $re}"
if [ $qslog = yes ]; then
	exec foot -T "$title" "$term" quickshell log -f --no-color --log-times -- "$1"
elif [ -n "$re" ]; then
	# The pattern and paths go in as arguments, never spliced into the script.
	exec foot -T "$title" "$term" sh -c 're=$1; shift; tail -F -n 200 -- "$@" | grep -a --line-buffered -E -- "$re"' sh "$re" "$@"
else
	exec foot -T "$title" "$term" tail -F -n 200 -- "$@"
fi
