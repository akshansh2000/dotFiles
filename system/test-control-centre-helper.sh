#!/bin/sh
# Tests for system/usr/local/libexec/control-centre-helper (2026-11-13), run on
# the STAGED copy with --dry-run, so nothing is written and no root is needed:
#   sh system/test-control-centre-helper.sh
# Prints PASS/FAIL per case; exits non-zero if any case fails.
H="$(dirname "$0")/usr/local/libexec/control-centre-helper"
fails=0

pass() { echo "PASS $1"; }
fail() { echo "FAIL $1"; fails=$((fails + 1)); }

# accepts: exit 0 and the expected write lines
out=$(sh "$H" --dry-run charge-limit 80 2>/dev/null); rc=$?
if [ $rc -eq 0 ] &&
	printf '%s\n' "$out" | grep -qx 'write 80 -> /sys/class/power_supply/BAT0/charge_control_end_threshold' &&
	printf '%s\n' "$out" | grep -qx 'write 80 -> /etc/control-centre/charge-limit'
then pass "helper_accepts_valid: charge-limit 80"; else fail "helper_accepts_valid: charge-limit 80 (rc=$rc, out=$out)"; fi

out=$(sh "$H" --dry-run power-profile quiet 2>/dev/null); rc=$?
if [ $rc -eq 0 ] && printf '%s\n' "$out" | grep -qx 'write quiet -> /sys/firmware/acpi/platform_profile'
then pass "helper_accepts_valid: power-profile quiet"; else fail "helper_accepts_valid: power-profile quiet (rc=$rc, out=$out)"; fi

# sv actions: a service that is enabled here and not on the never-list
svc=$(ls /var/service | grep -vxE 'greetd|dbus|elogind|seatd' | head -n 1)
if [ -n "$svc" ]; then
	out=$(sh "$H" --dry-run sv-status "$svc" 2>/dev/null); rc=$?
	if [ $rc -eq 0 ] && [ "$out" = "run sv status /var/service/$svc" ]
	then pass "helper_accepts_valid: sv-status $svc"; else fail "helper_accepts_valid: sv-status $svc (rc=$rc, out=$out)"; fi
	out=$(sh "$H" --dry-run sv-restart "$svc" 2>/dev/null); rc=$?
	if [ $rc -eq 0 ] && [ "$out" = "run sv restart /var/service/$svc" ]
	then pass "helper_accepts_valid: sv-restart $svc"; else fail "helper_accepts_valid: sv-restart $svc (rc=$rc, out=$out)"; fi
fi
# backup-now: no value; wakes the backup service's snooze
if [ -d /var/service/backup ]; then
	out=$(sh "$H" --dry-run backup-now 2>/dev/null); rc=$?
	if [ $rc -eq 0 ] && [ "$out" = "run sv alarm /var/service/backup" ]
	then pass "helper_accepts_valid: backup-now"; else fail "helper_accepts_valid: backup-now (rc=$rc, out=$out)"; fi
fi
# status of a never-restart service is fine
if [ -d /var/service/greetd ]; then
	out=$(sh "$H" --dry-run sv-status greetd 2>/dev/null); rc=$?
	if [ $rc -eq 0 ] && [ "$out" = "run sv status /var/service/greetd" ]
	then pass "helper_accepts_valid: sv-status greetd"; else fail "helper_accepts_valid: sv-status greetd (rc=$rc, out=$out)"; fi
fi

# rejects: exit 2, nothing on stdout, and the helper's OWN message on stderr
# (dash also exits 2 when it can't open a missing file - that must not pass)
reject() {   # description, then the helper's arguments
	desc=$1; shift
	err=$(sh "$H" --dry-run "$@" 2>&1 >/dev/null)
	out=$(sh "$H" --dry-run "$@" 2>/dev/null); rc=$?
	if [ $rc -eq 2 ] && [ -z "$out" ] && printf '%s' "$err" | grep -q '^control-centre-helper: '
	then pass "helper_rejects_bad_input: $desc"
	else fail "helper_rejects_bad_input: $desc (rc=$rc, out=$out, err=$err)"; fi
}
reject "limit 59"            charge-limit 59
reject "limit 101"           charge-limit 101
reject "limit abc"           charge-limit abc
reject "limit injection"     charge-limit "60; rm -rf /"
reject "limit 80 extra"      charge-limit 80 extra
reject "limit empty"         charge-limit ""
reject "limit 080 (octal?)"  charge-limit 080
reject "profile turbo"       power-profile turbo
reject "profile injection"   power-profile 'quiet; reboot'
reject "unknown verb"        reboot
reject "no arguments"
reject "backup-now extra"    backup-now now
reject "backup-now injection" backup-now '; reboot'
reject "restart greetd"      sv-restart greetd
reject "restart dbus"        sv-restart dbus
reject "restart elogind"     sv-restart elogind
reject "restart seatd"       sv-restart seatd
reject "sv no such service"  sv-restart no-such-service
reject "sv path escape"      sv-restart ../../etc
reject "sv dot name"         sv-status .hidden
reject "sv dash name"        sv-status -x
reject "sv injection"        sv-restart 'iwd; reboot'
reject "sv slash"            sv-status iwd/log
reject "sv empty"            sv-status ""
reject "sv extra arg"        sv-restart iwd extra

[ $fails -eq 0 ] && echo "all passed" || echo "$fails failed"
exit $fails
