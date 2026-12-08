---
title: Backups
order: 27
icon: F006F
paths:
  scripts:
    - path: system/usr/local/libexec/backup/backup
      note: run / dry-run / snapshot-test / restore; installed to /usr/local/libexec/backup/
    - path: system/usr/local/libexec/backup/backup-status
      note: writes status.json atomically, stamps updated
    - path: system/test-backup.sh
      note: tests on a throwaway local repo, no root; test-backup-snapshot.sh needs sudo
  config:
    - path: system/etc/backup/env
      note: repository, paths, schedule (-H16), retention; installed to /etc/backup/env
    - path: system/etc/backup/excludes
      note: caches, node_modules, trash, toolchain downloads
    - path: /etc/backup/password
      note: root-only, never in the repo; a copy is in Bitwarden
  services:
    - path: system/etc/sv/backup/
      note: snooze -H16 -s 1d -t /var/lib/backup/last-ok; installed to /etc/sv/backup/
  logs:
    - /var/log/backup/current
    - path: /var/lib/backup/status.json
      note: result, phase, progress, snapshots, iCloud state; read by this app
  mac:
    - path: backup/mac/
      note: backup-mac + icloud-state, deployed to the Mac mini's ~/.local/bin
checks:
  - enabled: backup
  - proc: snooze
  - pkg: restic
  - pkg: snooze
  - path: /var/lib/backup/status.json
  - fresh: /var/lib/backup/last-ok 48h
  - fresh: /var/lib/backup/last-prune 8d
---
A daily restic backup of the laptop, written over Tailscale SSH straight into the Mac mini's iCloud Drive. Encrypted, deduplicated, and run as root by a runit service.

## At a glance
- What: /home/akshansh (all of it), /etc, /root, /usr/local, iwd, bluetooth and tailscale state
- Where: iCloud Drive/Backups/void-laptop, via the Mac mini
- When: 16:00 daily; a missed slot runs on wake
- Keeps: 7 daily, 4 weekly, 12 monthly
- Size: about 7 GB in iCloud for 20 GB of files

## A run
- a read-only btrfs snapshot of / is bind-mounted in a private namespace: every file as of one instant
- skipped on battery under 30 %; fails if the Mac has under 10 GB free or the clock says before 2026
- waits for iCloud to upload, then evicts the packs from the Mac's disk
- weekly, once the last good prune is 6.5+ days old: forget, prune, `restic check`; a failed prune retries the next day, and a failed backup after 1 h
```sh
sudo sv alarm backup
```

## Restore
- lands in TARGET plus the full path; TARGET is root-only (0700)
- whole machine: README, Fresh install, step 9
```sh
sudo /usr/local/libexec/backup/backup restore latest /home/akshansh/some/path /tmp/restore
```
> [!IMPORTANT]
> The Mac keeps packs cloud-only, and nothing started over ssh can make iCloud download one, so `backup` asks the Mac to fetch exactly the packs a restore needs.

## Status
- `status.json` changes on every step; `/run/backup.lock` is held during a run
- the log is readable without sudo; `sv status backup` needs sudo

## Known issues
> [!WARNING]
> Tailscale SSH on the Mac exits 0 for every command: the helper's JSON `.ok` is the only failure signal.
> [!CAUTION]
> icloud_pending is only refreshed during a run.
> [!NOTE]
> `restic check` reads metadata only; reading every pack needs them all downloaded on the Mac.
