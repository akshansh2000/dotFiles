---
title: Idle, lock & lid
order: 24
icon: F033E
paths:
  services:
    - path: sv/swayidle/
      note: the 5/10/30 ladder; stopped while something inhibits
    - path: sv/swayidle-sleep/
      note: lock before sleep, keyboard light after resume; never paused
    - path: sv/screensaver-inhibit/
      note: owns org.freedesktop.ScreenSaver for Firefox
  scripts:
    - path: river/idle.sh
      note: dim/undim, off/on, lid-off/lid-on, kbd-restore
    - path: lock/lock.sh
      note: the one definition of "lock"
    - river/screensaver-inhibit.py
    - path: river/lid.sh
      note: lid close/open, bound with map-switch
    - path: river/session-menu.sh
      note: Super+Shift+Q, screen off / suspend / ...
    - quickshell/control/scripts/idle-lock-status.py
    - quickshell/control/scripts/idle-lock-keep-awake.py
    - quickshell/control/scripts/idle-lock-screen-off.sh
  keys:
    - path: river/keybindings.conf
      note: Session / lock
    - path: river/keybindings.conf
      note: Lid switch
  system:
    - path: /etc/elogind/logind.conf
      note: only HandleLidSwitchExternalPower=ignore is changed
    - /sys/power/mem_sleep
  ui:
    - quickshell/control/sections/IdleLock.qml
  logs:
    - path: /tmp/runsvdir-user.log
      note: screensaver-inhibit's inhibit/uninhibit lines
    - path: /var/log/socklog/everything/current
      note: river-lid lines
checks:
  - sv: swayidle-sleep
  - sv: screensaver-inhibit
  - pkg: swaylock
  - pkg: swayidle
  - pkg: wlopm
---
swayidle dims at 5 min, blanks at 10 and locks at 30; swaylock locks before every sleep. river handles the lid on AC, elogind on battery.

## At a glance
- Ladder: dim 5 · off 10 · lock 30 min, no suspend
- Lock: swaylock (wallpaper background), Super+Control+Q, river and niri
- Lid on AC: `lid.sh` locks + panel off
- Sleep: s2idle only (no deep)

## Ladder
- `sv/swayidle` holds the timeouts, `sv/swayidle-sleep` the before-sleep lock: a lid closed during a video still locks
- `screensaver-inhibit.py` stops the ladder while Firefox plays video; mpv uses Wayland's inhibitor
- keep awake takes the same D-Bus inhibit; it pauses the 30-min lock too
- `sv/swayidle` is down by design while inhibited, so it is no health check
> [!IMPORTANT]
> swaylock replaced waylock on 2026-12-16: waylock 1.3 needs wp_single_pixel_buffer_manager_v1, which niri doesn't offer, so it never locked under niri (not even before sleep). The ring shows only while typing.

## Lid
- `logind.conf` changes only HandleLidSwitchExternalPower=ignore; `lid.sh` logs as river-lid
> [!WARNING]
> HoldoffTimeoutSec=30s: elogind ignores the lid for 30 s after resume. It looks like a broken lid switch; it isn't.
> [!CAUTION]
> Don't restart elogind for `logind.conf`: polkit loses the active session. Reboot.

## Known issues
> [!WARNING]
> s2idle on battery drains it to 0 → clock resets to 2023 → TLS fails until chrony syncs. Planned fix: hibernate after a while (swap is big enough; needs resume=).
> [!NOTE]
> If swaylock crashes the session stays locked: Ctrl+Alt+F2, log in, `pkill swaylock`, then log the session out.
