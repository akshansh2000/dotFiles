# Mac side of the laptop backup

The laptop's restic backup (`/usr/local/libexec/backup/backup`, staged in
`system/`) writes over sftp (Tailscale SSH) into the Mac mini's iCloud Drive,
`~/Library/Mobile Documents/com~apple~CloudDocs/Backups/void-laptop`. Apple's
client uploads it. These two tools run on the Mac:

| File | Deployed to | What it does |
|---|---|---|
| `icloud-state.swift` | `~/.local/bin/icloud-state` | JSON: how many files under a folder are uploaded / cloud-only (macOS's own flags) |
| `backup-mac` | `~/.local/bin/backup-mac` | `state`, `prefetch`, `settle`, `fetch`: see its header |

Deploy (no sudo needed):

```sh
scp backup/mac/backup-mac mac-mini:.local/bin/ && ssh mac-mini chmod +x .local/bin/backup-mac
scp backup/mac/icloud-state.swift mac-mini:/tmp/ && ssh mac-mini 'swiftc -O -o ~/.local/bin/icloud-state /tmp/icloud-state.swift'
backup/mac/test-backup-mac.sh     # uses a throwaway iCloud folder, deleted afterwards
```

Things learned the hard way (2026-12-08):
- A process started over ssh does not trigger iCloud downloads: a cloud-only
  file reads as 0 bytes (`cat`) or fails with "Failure" (sftp). Hence
  `prefetch` before each backup and `fetch` before a restore.
- Tailscale SSH on the Mac returns exit status 0 for every command, so
  `backup-mac` always prints JSON with `"ok"` and callers check that.
- "Keep Downloaded" pinning can't be set from a script (Finder only).
- Optimize Mac Storage frees local copies only under disk pressure, so
  `settle` evicts uploaded packs itself after each run.
