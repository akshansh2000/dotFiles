---
title: Services
order: 10
icon: F048B
paths:
  services:
    - path: sv/
      note: user services; ~/.local/sv links here
    - path: /var/service/
      note: system services (links to /etc/sv), root's
  scripts:
    - path: river/init
      note: starts runsvdir ~/.local/sv once per session
    - quickshell/control/scripts/services-status.py
  system:
    - path: system/services.txt
      note: the enabled system services, as last listed
    - path: system/etc/sv/greetd/run
      note: waits for elogind's check (staged; package file)
    - path: system/etc/sv/elogind/check
      note: up = login1 on the bus (staged; new file)
    - system/update-lists.sh
  logs:
    - path: /tmp/runsvdir-user.log
      note: every user service's output
    - path: /var/log/socklog/
      note: system services, via vlogger
  ui:
    - quickshell/control/sections/Services.qml
checks:
  - proc: runsvdir
  - enabled: dbus
  - proc: dbus-daemon
  - enabled: elogind
  - proc: elogind-daemon
---
Two runit trees: the session's own daemons under `sv/`, yours to restart, and the system's under `/var/service/`, which need sudo.

## At a glance
- User supervisor: runsvdir ~/.local/sv, from `river/init`
- System supervisor: runit's own, `sv status` needs root
- User logs: `/tmp/runsvdir-user.log`
- System logs: `/var/log/socklog/`

## User services
- no systemd --user on Void, so runit supervises them: a crash restarts it, and a dead mako or bar is no longer silent
- they inherit `river/init`'s environment, not river's later changes: init exports what they need itself
> [!IMPORTANT]
> river is not a service: it must run inside greetd's elogind session, and restarting a compositor only brings back an empty desktop.
> [!CAUTION]
> Never `pkill waybar` and relaunch it: runit starts a second one. Restart through sv.
```sh
sv restart ~/.local/sv/waybar
```

## Logs
- no service has a log/ of its own: all share `/tmp/runsvdir-user.log`, untagged, gone at reboot
- system services log through `vlogger -t NAME` into socklog; auth lines land in secure/
> [!NOTE]
> svlogd's first timestamp is UTC; the syslog one after it is local time.

## System services
- `system/services.txt` is `ls /var/service`, written by `update-lists.sh`
- polkitd has no service: D-Bus starts it on demand
- state here comes from the runsv tree in /proc, best-effort

## Known issues
> [!WARNING]
> elogind restart-looped every second: greetd's PAM session bus-activated it at boot before runsv started it, so runit's copy kept exiting "already running". Fix staged 2026-12-07: `run` waits up to 15 s for `check` (login1 on the bus). Verify after a reboot.
> [!NOTE]
> tailscaled (enabled 2026-11-25) is missing from `system/services.txt`.
