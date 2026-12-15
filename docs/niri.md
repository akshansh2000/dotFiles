---
title: niri session
order: 13
icon: F0570
paths:
  config:
    - path: niri/config.kdl.tmpl
      note: the source; apply-theme.sh renders config.kdl (never edit that)
    - path: niri/startup.sh
      note: D-Bus env, stale portals, the user-service supervisor
    - path: waybar/config-niri.jsonc
      note: the bar under niri; includes config.jsonc
  scripts:
    - path: niri/stash.sh
      note: Super+Y / Super+Shift+Y hide and unhide
    - path: river/session-wrapper.sh
      note: shared with river; picks XDG_CURRENT_DESKTOP and the log
  services:
    - path: sv/wideriver/run
      note: waits while niri is the session
    - path: sv/kanshi/run
      note: stands down; niri sets the outputs itself
    - path: sv/waybar/run
      note: picks config-niri.jsonc under niri
  logs:
    - path: ~/.local/state/niri/
      note: one niri.log per login, 5 kept
checks:
  - pkg: niri
  - pkg: xwayland-satellite
  - pkg: xdg-desktop-portal-gnome
---
niri is the second session next to river, picked in tuigreet's session menu (F3). Since 2026-12-15 it is the one in daily use; river stays one pick away.

## At a glance
- Login: tuigreet F3 → Niri; it remembers the last pick
- Mod: Super (Alt only when niri runs nested inside river)
- Keys: niri's defaults plus every river app key; Super+Shift+/ lists them
- Session test: niri running and river not, checked live with pgrep

## Living alongside river
- the session bus and its portals outlive a login: both sessions stop leftover portals at start
- `startup.sh` restarts the user-service supervisor if it still carries river's environment
- wideriver and kanshi wait while niri runs; waybar swaps its config
- no wlopm here: idle.sh uses niri's power-off/on-monitors, and niri turns the lid panel off itself
> [!IMPORTANT]
> `niri --session` is needed for screen sharing: only then does niri offer the ScreenCast interface xdg-desktop-portal-gnome uses.

## Keys that differ from river
- Super+V clipboard, so floating is Super+Space
- Super+Shift+P is the PATH menu; niri's monitor power-off key is dropped
- Ctrl+Print opens niri's screenshot UI; Print and Super+Print stay grim
- Super+Y / Super+Shift+Y hide and unhide, the same as river
- Super+U / Super+I move between workspaces
