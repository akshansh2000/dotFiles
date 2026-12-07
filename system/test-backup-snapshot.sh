#!/bin/bash
# Root-only tests for the backup's btrfs snapshot stage (Task 4, 2026-12-08),
# run on the STAGED script:  sudo system/test-backup-snapshot.sh
# Takes a real read-only snapshot of / and deletes it again; changes nothing else.
[ "$(id -u)" = 0 ] || { echo "run with sudo"; exit 1; }
B="$(cd "$(dirname "$0")" && pwd)/usr/local/libexec/backup/backup"
SNAP=/.snapshots/backup
fails=0
pass() { echo "PASS $1"; }
fail() { echo "FAIL $1${2:+ ($2)}"; fails=$((fails + 1)); }

echo "nested subvolumes (appear empty inside a snapshot):"; btrfs subvolume list / | sed 's/^/  /'
mounts_before=$(findmnt -rno TARGET | sort)

out=$("$B" snapshot-test 2>&1); rc=$?
echo "$out" | sed 's/^/  | /'
# every backed-up path is bound from the snapshot inside the namespace
n=$(. /etc/backup/env; echo $BACKUP_PATHS | wc -w)
if [ $rc -eq 0 ] && [ "$(echo "$out" | grep -c '\[/.snapshots/backup')" -ge "$n" ]
then pass snapshot_binds_all_paths; else fail snapshot_binds_all_paths "rc=$rc"; fi
echo "$out" | grep -qx 'frozen: ok' && pass snapshot_is_frozen || fail snapshot_is_frozen
[ ! -e "$SNAP" ] && pass snapshot_removed_after || fail snapshot_removed_after
[ "$(findmnt -rno TARGET | sort)" = "$mounts_before" ] && pass host_mounts_unchanged || fail host_mounts_unchanged

# a run killed with -9 (with its children, as a crash or power loss would)
# leaves the snapshot; the next run removes it and succeeds. Killing only the
# parent is not enough: a child inherits the lock fd and holds it, by design.
BACKUP_TEST_HOLD=30 "$B" snapshot-test >/dev/null 2>&1 & pid=$!
for _ in $(seq 50); do [ -e "$SNAP" ] && break; sleep 0.2; done
pkill -9 -P $pid; kill -9 $pid; wait $pid 2>/dev/null
[ -e "$SNAP" ] && left=1 || left=0
"$B" snapshot-test >/dev/null 2>&1; rc=$?
if [ $left = 1 ] && [ $rc -eq 0 ] && [ ! -e "$SNAP" ]
then pass leftover_snapshot_cleaned; else fail leftover_snapshot_cleaned "left=$left rc=$rc"; fi
[ "$(findmnt -rno TARGET | sort)" = "$mounts_before" ] && pass host_mounts_unchanged_after_kill || fail host_mounts_unchanged_after_kill

[ $fails -eq 0 ] && echo "all passed" || echo "$fails failed"
[ $fails -eq 0 ]
