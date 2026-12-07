#!/bin/bash
# Tests for the Mac-side backup helpers (icloud-state, backup-mac), run from
# the laptop against a throwaway iCloud Drive folder that is deleted at the end.
# Needs: ssh/sftp to mac-mini, both tools deployed to ~/.local/bin on the Mac.
# Takes a few minutes: it waits for real iCloud uploads.
# Tailscale SSH returns exit 0 for everything, so failures are checked via .ok.

MAC=${MAC:-mac-mini}
BIN=/Users/akshansh/.local/bin
CLOUD='Library/Mobile Documents/com~apple~CloudDocs'
T="$CLOUD/claude-backup-test"
TQ="/Users/akshansh/$T"            # absolute, for REPO=
ID=0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef
pass=0 fail=0
check() {   # check NAME CMD...
	local name=$1; shift
	if "$@"; then echo "PASS $name"; pass=$((pass+1)); else echo "FAIL $name"; fail=$((fail+1)); fi
}
mac() { ssh "$MAC" "$@"; }
st() { mac "$BIN/icloud-state '$TQ'"; }
wait_for() {   # wait_for SECONDS JQ_EXPR : poll icloud-state until the expression is true
	local end=$((SECONDS+$1))
	while [ $SECONDS -lt $end ]; do st | jq -e "$2" >/dev/null 2>&1 && return 0; sleep 5; done
	return 1
}
cleanup() { sftp -q -b - "$MAC" >/dev/null 2>&1 <<-EOF
	-rm "$T/data/01/$ID"
	-rm "$T/config"
	-rmdir "$T/data/01"
	-rmdir "$T/data"
	-rmdir "$T"
	EOF
}
trap cleanup EXIT

tmp=$(mktemp -d); head -c 300000 /dev/urandom > "$tmp/pack"; head -c 1000 /dev/urandom > "$tmp/config"
cleanup
sftp -q -b - "$MAC" >/dev/null <<EOF
mkdir "$T"
mkdir "$T/data"
mkdir "$T/data/01"
put "$tmp/pack" "$T/data/01/$ID"
put "$tmp/config" "$T/config"
EOF

check state_json        wait_for 30 '.files==2' 
check uploads_finish    wait_for 180 '.files==2 and .uploaded==2 and .pending==0'
check list_items        sh -c "ssh $MAC \"$BIN/icloud-state '$TQ' --list\" | jq -e '.items|length==2' >/dev/null"
check helper_state      sh -c "ssh $MAC \"REPO='$TQ' $BIN/backup-mac state\" | jq -e 'has(\"pending\") and has(\"free_bytes\") and has(\"at\")' >/dev/null"
check settle_evicts     sh -c "ssh $MAC \"REPO='$TQ' $BIN/backup-mac settle 120\" | jq -e '.evicted==1 and .pending==0' >/dev/null"
check config_not_evicted wait_for 5 '.dataless==1'
check fetch_restores    sh -c "printf '%s\n' $ID | ssh $MAC \"REPO='$TQ' $BIN/backup-mac fetch\" | jq -e '.fetched==1' >/dev/null"
check fetch_data_equal  sh -c "[ \"\$(ssh $MAC \"shasum -a 256 '$TQ/data/01/$ID'\" | cut -d' ' -f1)\" = \"\$(sha256sum '$tmp/pack' | cut -d' ' -f1)\" ]"
mac "brctl evict '$TQ/config'" >/dev/null
check prefetch_downloads sh -c "ssh $MAC \"REPO='$TQ' $BIN/backup-mac prefetch\" >/dev/null && ssh $MAC \"$BIN/icloud-state '$TQ'\" | jq -e '.dataless==0' >/dev/null"
check fetch_rejects_junk sh -c "printf 'not-an-id\n' | ssh $MAC \"REPO='$TQ' $BIN/backup-mac fetch\" 2>/dev/null | jq -e '.ok==false and (.error|test(\"pack id\"))' >/dev/null"
check unknown_verb     sh -c "ssh $MAC '$BIN/backup-mac bogus' 2>/dev/null | jq -e '.ok==false and (.error|test(\"usage\"))' >/dev/null"
check ok_field         sh -c "ssh $MAC \"REPO='$TQ' $BIN/backup-mac state\" | jq -e '.ok==true' >/dev/null"

rm -rf "$tmp"
echo "$pass passed, $fail failed"
[ $fail -eq 0 ]
