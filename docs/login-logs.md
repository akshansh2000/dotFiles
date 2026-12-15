---
title: Login & logs
order: 12
icon: F0EB8
paths:
  login:
    - path: system/etc/greetd/config.toml
      note: staged copy of /etc/greetd/config.toml
    - /etc/greetd/config.toml
    - path: river/session-wrapper.sh
      note: bus, PATH, XDG_*, river.log rotation
    - river/dbus-address.sh
    - path: system/etc/polkit-1/rules.d/50-greeter-power.rules
      note: the greeter's power menu, from a cold boot
    - path: system/etc/default/grub
      note: console=tty12
  logs:
    - path: /var/log/socklog/
      note: the system log, group socklog
    - path: ~/.local/state/river/
      note: one river.log per login, 5 kept
    - path: ~/.local/state/niri/
      note: the same for niri sessions
    - path: /tmp/runsvdir-user.log
      note: every user service
    - path: /run/user/1000/quickshell/
      note: binary; read with quickshell log
  scripts:
    - quickshell/control/scripts/login-logs-list.py
    - quickshell/control/scripts/login-logs-follow.sh
  ui:
    - quickshell/control/sections/LoginLogs.qml
checks:
  - enabled: greetd
  - proc: greetd
  - pkg: tuigreet
  - enabled: socklog-unix
  - proc: socklog
  - enabled: nanoklogd
  - proc: nanoklogd
---
greetd and tuigreet log you in on VT1 and start river, or niri if picked with F3, through `session-wrapper.sh`. Every log is listed here; system logs need no sudo.

## At a glance
- Greeter: greetd + tuigreet, VT1, as _greeter
- System: `/var/log/socklog/`, one dir per filter
- Session: `~/.local/state/river/` or `~/.local/state/niri/`, one file per login
- User services: `/tmp/runsvdir-user.log`
- Quickshell: `/run/user/1000/quickshell/`

## Login
- `session-wrapper.sh` is required: no login shell runs under greetd, so it sets XDG_*, PATH and the bus (`dbus-address.sh`) before river starts
- Void's account is _greeter, not the stock config's "greeter"
- greetd has no reload: a new `/etc/greetd/config.toml` applies at the next boot
> [!IMPORTANT]
> Keep `50-greeter-power.rules`: on a cold boot polkit doesn't count the greeter's session as active, so its power menu is refused without it.
> [!WARNING]
> Never `sv restart greetd` from inside river: it logs you out.

## Logs
- socklog exists because daemon output once hit the console and garbled tuigreet
- `grub` sets console=tty12: kernel and boot messages go to VT12 (Ctrl+Alt+F12), the boot screen stays blank
- dmesg needs root here: read socklog's kernel/ instead
- after an unexplained logout, read river.log.1
```sh
grep -aiE 'greetd|elogind|polkit|loginctl' /var/log/socklog/*/current
```
> [!CAUTION]
> A boot that breaks shows nothing: press e in GRUB and drop console=tty12.

## Known issues
> [!NOTE]
> elogind's e-poweroff / e-reboot segfaults at shutdown are harmless: they happen on the path that works.
