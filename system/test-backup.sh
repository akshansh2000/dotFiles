#!/bin/bash
# Tests for the laptop backup (system/usr/local/libexec/backup/), run on the
# STAGED copies as the normal user against a throwaway local restic repo: no
# root, no snapshot, no Mac (except the "unreachable" case, which aims at a
# documentation address that never answers):
#   system/test-backup.sh
# Prints PASS/FAIL per case; exits non-zero if any case fails.
D="$(cd "$(dirname "$0")" && pwd)/usr/local/libexec/backup"
B="$D/backup" S="$D/backup-status"
fails=0
pass() { echo "PASS $1"; }
fail() { echo "FAIL $1${2:+ ($2)}"; fails=$((fails + 1)); }
check() { local n=$1; shift; if "$@"; then pass "$n"; else fail "$n"; fi; }

T=$(mktemp -d /tmp/backup-test.XXXXXX)
trap 'rm -rf "$T"' EXIT
mkdir -p "$T/data/.cache" "$T/power/AC0" "$T/power/BAT0" "$T/bin"
echo hello > "$T/data/keep.txt"; echo junk > "$T/data/.cache/junk.txt"
echo 1 > "$T/power/AC0/online"; echo Charging > "$T/power/BAT0/status"; echo 80 > "$T/power/BAT0/capacity"
echo test-password > "$T/password"
printf '%s\n' "$T/data/.cache" > "$T/excludes"
cat > "$T/env" <<EOF
RESTIC_REPOSITORY='$T/repo'
RESTIC_PASSWORD_FILE='$T/password'
RESTIC_CACHE_DIR='$T/cache'
BACKUP_SFTP_ARGS='-o UserKnownHostsFile=$T/known_hosts'
export RESTIC_REPOSITORY RESTIC_PASSWORD_FILE RESTIC_CACHE_DIR
BACKUP_PATHS='$T/data'
BACKUP_EXCLUDES='$T/excludes'
MAC=nobody@192.0.2.1
MAC_HELPER=/nonexistent
BACKUP_KEEP='--keep-daily 7'
BACKUP_SCHEDULE='-H16'
EOF
export BACKUP_ENV="$T/env" BACKUP_STATUS="$T/status.json" BACKUP_LOCK="$T/lock" \
	BACKUP_LASTOK="$T/last-ok" BACKUP_LASTPRUNE="$T/last-prune" BACKUP_POWER_DIR="$T/power" \
	BACKUP_NO_SNAPSHOT=1 BACKUP_NO_MAC=1 BACKUP_RETRY_WAIT=1 BACKUP_BUSY_WAIT=0
restic -r "$T/repo" --password-file "$T/password" init -q >/dev/null 2>&1 || { echo "cannot init test repo"; exit 1; }
st() { jq -r "$1" "$BACKUP_STATUS" 2>/dev/null; }

# status_atomic: init writes a valid file, schema 1, running, mode 644
"$S" init
check status_atomic sh -c "[ \"\$(jq -r '.schema,.result' '$BACKUP_STATUS' | tr '\n' ' ')\" = '1 running ' ] && [ \"\$(stat -c %a '$BACKUP_STATUS')\" = 644 ] && ! ls '$T'/status.json.* >/dev/null 2>&1"

# status_set: string and raw JSON values
"$S" set error=boom snapshot_count:=3
check status_set sh -c "[ \"\$(jq -r '.error' '$BACKUP_STATUS')\" = boom ] && [ \"\$(jq '.snapshot_count' '$BACKUP_STATUS')\" = 3 ]"

# status_updated: every write stamps .updated (ISO-8601), and it moves forward
"$S" set x=1; u1=$(st .updated); sleep 1.1; "$S" set x=2; u2=$(st .updated)
if printf '%s' "$u1" | grep -qE '^20[0-9]{2}-[0-9]{2}-[0-9]{2}T[0-9:]{8}[+-][0-9]{2}:[0-9]{2}$' && [ "$u1" != "$u2" ]
then pass status_updated; else fail status_updated "u1=$u1 u2=$u2"; fi

# run_ok: a run backs up, records the snapshot and touches last-ok
"$B" run >"$T/out" 2>&1; rc=$?
if [ $rc -eq 0 ] && [ "$(st .result)" = ok ] && st .snapshot_id | grep -qE '^[0-9a-f]{64}$' &&
	[ "$(st .snapshot_count)" = 1 ] && [ "$(st '.snapshots|length')" = 1 ] && [ -e "$BACKUP_LASTOK" ] &&
	st .next_run | grep -qE '^20[0-9]{2}-.*T16:00:00'
then pass run_ok; else fail run_ok "rc=$rc $(tail -3 "$T/out" | tr '\n' ' ') status=$(cat "$BACKUP_STATUS")"; fi

# excludes: the .cache file is not in the snapshot, keep.txt is
ls_out=$(restic -r "$T/repo" --password-file "$T/password" ls latest 2>/dev/null)
check excludes sh -c "printf '%s\n' \"\$1\" | grep -q 'keep.txt' && ! printf '%s\n' \"\$1\" | grep -q 'junk.txt'" _ "$ls_out"

# already_running: with the lock held, run exits 0 quickly and leaves status alone
before=$(cat "$BACKUP_STATUS")
( flock 9; sleep 5 ) 9>"$BACKUP_LOCK" & holder=$!; sleep 0.5
start=$SECONDS; "$B" run >/dev/null 2>&1; rc=$?
if [ $rc -eq 0 ] && [ $((SECONDS - start)) -le 2 ] && [ "$(cat "$BACKUP_STATUS")" = "$before" ]
then pass already_running; else fail already_running "rc=$rc"; fi
kill $holder 2>/dev/null; wait $holder 2>/dev/null

# alarm_survives: SIGALRM (sv alarm = "back up now") must not kill a running backup
head -c 200M /dev/urandom > "$T/data/big"
"$B" run >"$T/out" 2>&1 & pid=$!; sleep 1; kill -ALRM $pid 2>/dev/null; wait $pid; rc=$?
if [ $rc -eq 0 ] && [ "$(st .result)" = ok ]; then pass alarm_survives; else fail alarm_survives "rc=$rc $(tail -2 "$T/out" | tr '\n' ' ')"; fi
rm -f "$T/data/big"

# progress_written: during the upload .progress shows a fraction below 1; at the end it is 1
head -c 300M /dev/urandom > "$T/data/big2"
BACKUP_PROGRESS_EVERY=0 "$B" run >"$T/out" 2>&1 & pid=$!
seen=0
while kill -0 $pid 2>/dev/null; do
	p=$(jq -r '.progress.percent // empty' "$BACKUP_STATUS" 2>/dev/null)
	[ -n "$p" ] && awk -v p="$p" 'BEGIN { exit !(p < 1) }' && seen=1
	sleep 0.05
done
wait $pid
if [ $seen = 1 ] && [ "$(st .progress.percent)" = 1 ] && [ "$(st .progress.bytes_total)" -gt 300000000 ]
then pass progress_written; else fail progress_written "seen=$seen final=$(st .progress)"; fi
rm -f "$T/data/big2"

# integrity_check_field: the weekly restic check lands in .last_integrity_check (no old .last_check)
BACKUP_FORCE_WEEKLY=1 "$B" run >/dev/null 2>&1
check integrity_check_field sh -c "[ \"\$(jq -r .last_integrity_check.result '$BACKUP_STATUS')\" = ok ] && [ \"\$(jq -r 'has(\"last_check\")' '$BACKUP_STATUS')\" = false ]"

# battery_low_skips: discharging below 30 % -> skipped, not failed
echo 0 > "$T/power/AC0/online"; echo Discharging > "$T/power/BAT0/status"; echo 20 > "$T/power/BAT0/capacity"
"$B" run >/dev/null 2>&1
check battery_low_skips sh -c "[ \"\$(jq -r .result '$BACKUP_STATUS')\" = skipped ]"
echo 1 > "$T/power/AC0/online"; echo Charging > "$T/power/BAT0/status"; echo 80 > "$T/power/BAT0/capacity"

# unreachable: Mac checks on, Mac never answers -> failed, error names the Mac, quick exit
start=$SECONDS; BACKUP_NO_MAC=0 "$B" run >/dev/null 2>&1; rc=$?
if [ $rc -ne 0 ] && [ $((SECONDS - start)) -le 30 ] && [ "$(st .result)" = failed ] && st .error | grep -qi mac
then pass unreachable; else fail unreachable "rc=$rc t=$((SECONDS - start)) err=$(st .error)"; fi

# clock_wrong: a clock in 2023 (the RTC-reset bug) -> failed with a clock error
cat > "$T/bin/date" <<'EOF'
#!/bin/sh
case "$*" in *%Y*) [ "$*" = +%Y ] && { echo 2023; exit; } ;; esac
exec /usr/bin/date "$@"
EOF
chmod +x "$T/bin/date"
PATH="$T/bin:$PATH" "$B" run >/dev/null 2>&1
check clock_wrong sh -c "[ \"\$(jq -r .result '$BACKUP_STATUS')\" = failed ] && jq -r .error '$BACKUP_STATUS' | grep -qi clock"

# stale_running: a "running" left by a killed run is replaced by the next run
"$S" set result=running started=2020-01-01T00:00:00+00:00
"$B" run >/dev/null 2>&1
check stale_running sh -c "[ \"\$(jq -r .result '$BACKUP_STATUS')\" = ok ] && [ \"\$(jq -r .started '$BACKUP_STATUS')\" != 2020-01-01T00:00:00+00:00 ]"

# keeps history: init keeps the snapshot list and last_ok of the previous run
"$S" init
check init_keeps_history sh -c "[ \"\$(jq '.snapshots|length' '$BACKUP_STATUS')\" -ge 1 ] && [ \"\$(jq -r .last_ok '$BACKUP_STATUS')\" != null ]"

# restore_packs: restore names exactly the packs holding the requested data
# (BACKUP_NO_MAC prints them as "pack ID" instead of asking the Mac to fetch
# them) and the data comes back identical; for one file and for a folder with
# a subfolder. Expected packs come from the index, not from the helper's code.
mkdir -p "$T/data/sub/deep"; echo deep > "$T/data/sub/deep/x.txt"; head -c 20M /dev/urandom > "$T/data/sub/blob.bin"
"$B" run >/dev/null 2>&1
R() { restic -r "$T/repo" --password-file "$T/password" "$@"; }
sid=$(R snapshots latest --json | jq -r '.[0].id')
packmap=$(for i in $(R list index); do R cat index "$i"; done | jq -r '.packs[] | .id as $p | .blobs[] | "\(.id) \($p)"')
packs_of() { awk 'NR == FNR { w[$1] = 1; next } ($1 in w) { print $2 }' - <(printf '%s\n' "$packmap") | sort -u; }
want_file=$(R cat tree "$sid:$T/data" | jq -r '.nodes[] | select(.name == "keep.txt") | .content[]' | packs_of)
want_dir=$({ R cat tree "$sid:$T/data/sub" | jq -r '.nodes[] | select(.type == "file") | .content[]'
	R cat tree "$sid:$T/data/sub/deep" | jq -r '.nodes[].content[]'; } | packs_of)
"$B" restore latest "$T/data/keep.txt" "$T/r1" >"$T/out1" 2>"$T/err1"; rc1=$?
"$B" restore latest "$T/data/sub" "$T/r2" >"$T/out2" 2>"$T/err2"; rc2=$?
got_file=$(sed -n 's/^pack //p' "$T/out1" | sort -u); got_dir=$(sed -n 's/^pack //p' "$T/out2" | sort -u)
if [ $rc1 -eq 0 ] && [ $rc2 -eq 0 ] && [ -n "$want_file" ] && [ "$want_file" != "$want_dir" ] &&
	[ "$got_file" = "$want_file" ] && [ "$got_dir" = "$want_dir" ] &&
	cmp -s "$T/data/keep.txt" "$T/r1$T/data/keep.txt" && diff -r "$T/data/sub" "$T/r2$T/data/sub" >/dev/null
then pass restore_packs
else fail restore_packs "rc=$rc1/$rc2 want=$(echo $want_file | cut -c1-8)/$(echo "$want_dir" | wc -l) got=$(echo $got_file | cut -c1-8)/$(echo "$got_dir" | grep -c .) err=$(tail -1 "$T/err1")"; fi

# restore_missing: a path that is not in the snapshot fails and fetches nothing
"$B" restore latest "$T/data/nope" "$T/r3" >"$T/out3" 2>"$T/err3"; rc=$?
if [ $rc -ne 0 ] && ! grep -q '^pack ' "$T/out3" && grep -qi 'not in the snapshot' "$T/err3"; then pass restore_missing; else fail restore_missing "rc=$rc"; fi

# prune_cloud_only: on the Mac the data packs are cloud-only and unreadable
# over sftp; chmod 000 stands in for that. The weekly prune must still succeed
# (only tree packs, which are in the local cache, may be repacked). Many small
# backups, each adding a file that stays, make 10+ small packs still in use,
# which a plain prune repacks (reading them).
# Runs last: it leaves the old packs unreadable.
for i in $(seq 1 12); do head -c 50k /dev/urandom > "$T/data/small-$i.bin"; "$B" run >/dev/null 2>&1; done
find "$T/repo/data" -type f -exec chmod 000 {} +
BACKUP_FORCE_WEEKLY=1 "$B" run >"$T/out" 2>&1; rc=$?
if [ $rc -eq 0 ] && [ "$(st .result)" = ok ] && [ "$(st .last_prune.result)" = ok ] && [ "$(st .last_integrity_check.result)" = ok ]
then pass prune_cloud_only; else fail prune_cloud_only "rc=$rc result=$(st .result) prune=$(st .last_prune | tr -d "\n ") $(tail -2 "$T/out" | tr '\n' ' ')"; fi

age_days() { echo $(( ($(date +%s) - $(stat -c %Y "$1")) / 86400 )); }

# prune_not_due: the prune above succeeded, so a normal run within the week
# leaves it alone, and keeps .last_prune
at=$(st .last_prune.at); sleep 1.1
"$B" run >/dev/null 2>&1
if [ "$(st .result)" = ok ] && [ -n "$at" ] && [ "$at" != null ] && [ "$(st .last_prune.at)" = "$at" ]
then pass prune_not_due; else fail prune_not_due "before=$at after=$(st .last_prune.at)"; fi

# prune_failure_not_fatal: a prune that is due (last success 8 days ago, no
# forcing) and fails comes after the snapshot is saved: the run stays ok and
# touches last-ok (no hourly re-backup), the failure is kept in .last_prune,
# and last-prune keeps its old date so the next run tries again
sed 's/^BACKUP_KEEP=.*/BACKUP_KEEP=--keep-bogus/' "$T/env" > "$T/env-badkeep"
rm -f "$BACKUP_LASTOK"; touch -d '8 days ago' "$BACKUP_LASTPRUNE"
BACKUP_ENV="$T/env-badkeep" "$B" run >"$T/out" 2>&1; rc=$?
if [ $rc -eq 0 ] && [ "$(st .result)" = ok ] && [ -e "$BACKUP_LASTOK" ] && [ "$(st .last_prune.result)" = failed ] &&
	[ -n "$(st .last_prune.error)" ] && [ "$(age_days "$BACKUP_LASTPRUNE")" -ge 7 ]
then pass prune_failure_not_fatal; else fail prune_failure_not_fatal "rc=$rc result=$(st .result) prune=$(st .last_prune | tr -d "\n ")"; fi

# prune_retries: the next normal run prunes again (still due) and, now that it
# works, records ok and moves last-prune to now
"$B" run >/dev/null 2>&1
if [ "$(st .last_prune.result)" = ok ] && [ "$(age_days "$BACKUP_LASTPRUNE")" -eq 0 ] && [ "$(st .last_integrity_check.result)" = ok ]
then pass prune_retries; else fail prune_retries "prune=$(st .last_prune | tr -d "\n ")"; fi

# prune_first_run: no last-prune at all (a fresh install) means due
rm -f "$BACKUP_LASTPRUNE"; at=$(st .last_prune.at); sleep 1.1
"$B" run >/dev/null 2>&1
if [ "$(st .last_prune.at)" != "$at" ] && [ -e "$BACKUP_LASTPRUNE" ]
then pass prune_first_run; else fail prune_first_run "at=$(st .last_prune.at)"; fi

[ $fails -eq 0 ] && echo "all passed" || echo "$fails failed"
[ $fails -eq 0 ]
