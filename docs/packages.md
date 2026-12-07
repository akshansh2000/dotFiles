---
title: Packages & system files
order: 11
icon: F03D7
paths:
  config:
    - path: system/packages.txt
      note: every explicitly installed package (xbps-query -m), names only
    - path: system/services.txt
      note: the system services enabled in /var/service
    - path: system/etc/
      note: staged copies of /etc files; the repo copy is the truth
    - path: system/usr/local/libexec/
      note: the Control centre's root helper, staged
  scripts:
    - path: system/update-lists.sh
      note: re-writes both lists from xbps and /var/service; no sudo
    - path: system/install.sh
      note: status, or per file - diff, y/N, sudo install 644/755
    - path: quickshell/control/scripts/packages-state.py
      note: drift + staged/live comparison as JSON; tests next to it
  ui:
    - quickshell/control/sections/Packages.qml
  system:
    - /var/service/
    - path: /var/db/xbps/
      note: xbps's package database, incl. each package's file list + sha256
    - path: /etc/sv/tailscaled/conf
      note: not staged, on purpose (2026-11-25)
    - path: /etc/resolvconf.conf
      note: not staged, on purpose (2026-11-25)
checks:
  - path: system/packages.txt
  - path: system/services.txt
  - path: system/install.sh
---
Root-owned state lives in the dotfiles as `system/`: two inventories and copies of every /etc file the rice changed. Edit the repo copy, then install it; nothing is linked.

## At a glance
- Packages: `packages.txt` = `xbps-query -m`
- Services: `services.txt` = `ls /var/service` (its drift: the Services topic)
- Staged: `system/etc/`, `system/usr/local/libexec/`
- Installed as: root:root, 755 if executable, else 644

## Staged files
- `install.sh` alone lists each file's state; given files, it diffs, asks y/N and sudo-installs (needs a terminal)
- polkit's rules.d is polkitd-only: those two compare only with sudo
> [!IMPORTANT]
> Copies, not symlinks: every file makes root act (rc.local, udev, polkit, greetd), so a link into $HOME would bypass sudo. polkitd can't enter the 0700 $HOME anyway.
> [!WARNING]
> Only the exec bit is copied: taking the whole mode installed two files 664 (2026-10-10).

## Inventories
- re-run after package or service changes, then commit
- fresh install: `xargs -a packages.txt sudo xbps-install -S`
- wideriver, built into /usr/local, is in neither list
```sh
~/.config/system/update-lists.sh
```

## Not staged
- `/etc/sv/tailscaled/conf`, `/etc/resolvconf.conf`: on purpose (user, 2026-11-25)
- updates keep an edited config file (the new one lands as `FILE.new-VERSION`); other package files are replaced

## Known issues
> [!CAUTION]
> Nothing runs `update-lists.sh` by itself: the lists drift until it's run by hand.
> [!NOTE]
> Pending updates use the repo index on disk, as fresh as the last `xbps-install -S`.
