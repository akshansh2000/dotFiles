---
title: Overview
order: 0
icon: F0A1D
paths:
  repo:
    - path: ~/.config/
      note: the dotfiles repo, branch river-void-2026 (public on GitHub)
    - path: .gitignore
      note: a whitelist; a new config needs a ! line
    - path: AGENTS.md
      note: the working agreement for agents
  system:
    - path: system/
      note: staged copies of root-owned files (/etc, /usr/local/libexec)
    - path: system/install.sh
      note: no args = status vs live; FILE = diff, ask, sudo-install
    - path: system/update-lists.sh
      note: rewrites packages.txt and services.txt
  services:
    - path: sv/
      note: user runit services; ~/.local/sv links here
  docs:
    - path: docs/
      note: one topic per file = one section here
    - path: ~/.claude/projects/-home-akshansh--config/memory/
      note: the agent's memory; private, not in the repo
  ui:
    - quickshell/control/sections/Overview.qml
    - path: quickshell/control/scripts/overview-status.py
      note: glance + checks as JSON; tests next to it
checks:
  - sv: quickshell
---
The whole rice is one git repo at `~/.config`; this page is the system at a glance plus every topic's health checks in one list.

## At a glance
- Repo: `~/.config`, branch river-void-2026, public
- Root files: staged in `system/`, installed by hand
- Services: runit, user ones in `sv/`
- Topics: one Markdown file each in `docs/`

## Where things live
- `.gitignore` is a whitelist: anything not named there isn't tracked
- root-owned files are COPIES in `system/`, never symlinks: root reads them, and polkitd can't enter the 0700 home
- `AGENTS.md` holds the working agreement: discuss first, test in isolation, commit only when asked
- the agent's notes from every session are in its memory folder, outside the repo
```sh
~/.config/system/install.sh
```

## Health checks
- each doc's `checks:` lists what must hold: `sv: NAME` (user service up), `path: P` (exists), `proc: NAME` (a process runs), `enabled: NAME` (system service enabled), `pkg: NAME` (installed)
- run when this page opens, on `r`, on any doc edit, and on Refresh; nothing polls
- an unknown check type shows as "not understood" instead of breaking the list
> [!TIP]
> Add a check only once it's proven quiet: one that fails without cause gets ignored.

## Known issues
> [!NOTE]
> Checks only run while this window is open: no login notification or waybar dot yet (the rice-check plan).
