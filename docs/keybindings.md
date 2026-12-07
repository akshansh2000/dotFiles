---
title: Keybindings
order: 40
icon: F030C
paths:
  config:
    - path: river/keybindings.conf
      note: the master file; one `## ` heading per block
    - path: river/init
      note: holds the GENERATED block between the markers; never edit it
    - path: tmux/tmux.conf
      note: Alt = tmux (panes, splits, windows)
  scripts:
    - path: river/gen-keybindings.sh
      note: renders keybindings.conf into init; --apply replays it live
    - quickshell/control/scripts/keybindings-list.py
  ui:
    - quickshell/control/sections/Keybindings.qml
---
river's bindings live in `keybindings.conf`; `gen-keybindings.sh` renders them into a marked block of `init` and applies them live.

## At a glance
- Super: river (windows, tags, layouts)
- Alt: tmux, same hjkl / 1-9 as Super
- Rows: five pipe-separated fields; `raw` rows are shell
- Lock: Super+Control+Q · session menu: Super+Shift+Q

## Changing a binding
- edit `keybindings.conf`, then apply; `--apply` also unmaps rows you deleted
- `spawn` actions are quoted for you, every other action goes out verbatim
- media/brightness keys are bound in normal AND locked, so they work at the lock screen
```sh
~/.config/river/gen-keybindings.sh --apply
```
> [!CAUTION]
> The block in `init` looks like ordinary riverctl lines. A hand edit there works live, then vanishes at the next apply (Super+Tab, 2026-09-18).

## Live state
- riverctl can map and unmap, never list: what river runs is whatever the last apply sent
- `--check` exits 1 when `init` is behind `keybindings.conf`
```sh
~/.config/river/gen-keybindings.sh --check
```
> [!NOTE]
> River takes its bound combos before any window sees them, so "press a key" here only ever sees unbound keys.

## Choices
> [!IMPORTANT]
> Super+Q closes the window; the lock is Super+Control+Q (macOS habit). Every L combo was taken by move/resize.
- the screenshot key sends Super+Shift+S in hardware, so that combo gets satty
- the Armoury Crate button (XF86Launch1) toggles this window
