#!/usr/bin/env python3
"""Control centre, Login & logs section: every log on this machine, as JSON
(2026-12-03). Read-only, stdlib only, nothing slow (stat calls, no reading of
log contents beyond river.log's 1-line headers).

The section exists because the user once couldn't remember where the logs
were, so every entry says what writes it. Discovered, not a fixed list, where
the layout allows it:
  - socklog: every dir under /var/log/socklog, its svlogd `config` filter as
    the note (a dir whose filter is only `-*` is marked inert);
  - Quickshell: every instance under $XDG_RUNTIME_DIR/quickshell/by-id
    (log.qslog is binary: read it with `quickshell log`);
  - river: river.log and the rotated .1-.5 (session-wrapper.sh keeps 5);
  - user services: /tmp/runsvdir-user.log, plus any sv/*/log/ of their own;
  - apps: *.log under ~/.local/state and ~/.local/share/*/logs.
Root-only logs are listed too, unreadable, with the command that reads them.

Login facts come from /etc/greetd/config.toml (world-readable), the
river.log headers (one per login) and /proc.

  python3 -I login-logs-list.py
"""
import glob, json, os, re, sys, time

HOME = os.path.expanduser("~")


def entry(name, path, note="", kind="text", filt="", root_cmd="", history=False):
    """history: the filter also searches svlogd's rotated @*.s/@*.u files
    next to `current` (oldest first: their tai64n names sort by time)."""
    e = {"name": name, "path": path, "note": note, "kind": kind, "filter": filt, "history": history,
         "size": -1, "mtime": 0, "readable": False, "exists": False, "rootCmd": root_cmd}
    try:
        st = os.stat(path)
        e.update(exists=True, size=st.st_size, mtime=int(st.st_mtime),
                 readable=os.access(path, os.R_OK))
    except PermissionError:
        e["exists"] = True        # behind a dir we can't enter
    except OSError:
        pass
    return e


def socklog_note(config_text):
    """svlogd `config` -> what the dir collects, e.g. 'daemon.*' or
    'all but auth.* authpriv.*'. Only pattern lines (+/-/e/E) count; '!' is a
    processor, '#' a comment. svlogd selects every line until a pattern says
    otherwise, so a leading -* is implied and dropped; -* with nothing added
    back after it selects nothing (inert)."""
    pats = [l.strip() for l in config_text.splitlines()
            if l.strip() and l.strip()[0] in "+-eE"]
    if "-*" in pats:
        after = pats[pats.index("-*") + 1:]
        if not any(p[0] in "+eE" for p in after):
            return "inert (-*)"
        adds = [p[1:] for p in after if p[0] == "+"]
        drops = [p[1:] for p in after if p[0] == "-"]
        return " ".join(adds) + ("  minus " + " ".join(drops) if drops else "")
    drops = [p[1:] for p in pats if p[0] == "-"]
    return "all" + (" but " + " ".join(drops) if drops else "")


def socklog(base="/var/log/socklog"):
    out = []
    try:
        dirs = sorted(d for d in os.listdir(base) if os.path.isdir(os.path.join(base, d)))
    except OSError:
        return [entry("socklog", base, "not readable: are you in group socklog?",
                      root_cmd="sudo ls " + base)]
    for d in dirs:
        try:
            with open(os.path.join(base, d, "config")) as f:
                note = socklog_note(f.read())
        except OSError:
            note = ""
        try:
            old = len([f for f in os.listdir(os.path.join(base, d)) if f.startswith("@")])
        except OSError:
            old = 0
        if old:
            note += f"  ·  {old} rotated"
        out.append(entry(d, os.path.join(base, d, "current"), note))
    return out


def qs_instances(runtime):
    """Quickshell instances: by-id/<id>/log.qslog. The live shell is the one
    whose by-pid/<pid> link points at that id and whose pid exists."""
    base = os.path.join(runtime, "quickshell")
    live = {}
    for link in glob.glob(os.path.join(base, "by-pid", "*")):
        try:
            live[os.path.realpath(link)] = int(os.path.basename(link))
        except ValueError:
            pass
    out = []
    for d in sorted(glob.glob(os.path.join(base, "by-id", "*")), key=os.path.getmtime, reverse=True):
        cfg = ""
        try:
            with open(os.path.join(d, "log.log"), errors="replace") as f:
                m = re.search(r'Launching config: "([^"]+)"', f.read(4096))
                cfg = m.group(1).replace(HOME, "~") if m else ""
        except OSError:
            pass
        pid = live.get(os.path.realpath(d), 0)
        running = bool(pid) and os.path.exists(f"/proc/{pid}")
        note = (f"pid {pid}, running" if running else "not running") + (f"  ·  {cfg}" if cfg else "")
        out.append(entry("quickshell " + os.path.basename(d), os.path.join(d, "log.qslog"),
                         note, kind="qslog"))
    return out


def river_logs(state):
    out = []
    for i, suffix in enumerate([""] + [f".{n}" for n in range(1, 6)]):
        p = os.path.join(state, "river", "river.log" + suffix)
        if os.path.exists(p):
            out.append(entry("river.log" + suffix, p,
                             "this session: river, Xwayland, river/init" if i == 0
                             else f"{i} session{'s' if i > 1 else ''} ago"))
    return out


def app_logs():
    pats = [os.path.join(HOME, ".local/state/*/*.log"), os.path.join(HOME, ".local/state/*/*/*.log"),
            os.path.join(HOME, ".local/share/*/logs/*.log")]
    seen, out = set(), []
    for pat in pats:
        for p in sorted(glob.glob(pat)):
            if p in seen or "/river/" in p:
                continue
            seen.add(p)
            rel = p.replace(HOME + "/", "")
            out.append(entry(rel.split("/")[2] + "/" + os.path.basename(p), p, "~/" + rel))
    return out


def greetd_config(path="/etc/greetd/config.toml"):
    facts = {"path": path, "readable": False, "vt": "", "user": "", "command": "", "wrapper": "",
             "staged": os.path.join(HOME, ".config/system/etc/greetd/config.toml"), "stagedSame": None}
    try:
        with open(path) as f:
            text = f.read()
    except OSError:
        return facts
    facts["readable"] = True
    for key in ("vt", "user", "command"):
        m = re.search(r'^\s*%s\s*=\s*"?(.*?)"?\s*$' % key, text, re.M)
        if m:
            facts[key] = m.group(1)
    m = re.search(r"--session-wrapper\s+(\S+)", facts["command"])
    facts["wrapper"] = m.group(1) if m else ""
    try:
        with open(facts["staged"]) as f:
            facts["stagedSame"] = f.read() == text
    except OSError:
        pass
    return facts


def sessions(state):
    """One river.log per login (session-wrapper.sh): its first line is
    '=== session start YYYY-MM-DD HH:MM:SS +ZZZZ'."""
    out = []
    for suffix in [""] + [f".{n}" for n in range(1, 6)]:
        p = os.path.join(state, "river", "river.log" + suffix)
        try:
            with open(p, errors="replace") as f:
                head = f.readline()
        except OSError:
            continue
        m = re.match(r"=== session start (.+)$", head.strip())
        if m:
            out.append({"start": m.group(1), "file": p})
    return out


def boot_facts():
    f = {"boot": 0, "cmdline": "", "consoleTty12": False}
    try:
        with open("/proc/stat") as s:
            f["boot"] = next(int(l.split()[1]) for l in s if l.startswith("btime "))
        with open("/proc/cmdline") as c:
            f["cmdline"] = c.read().strip()
        f["consoleTty12"] = "console=tty12" in f["cmdline"].split()
    except (OSError, StopIteration):
        pass
    return f


def main():
    runtime = os.environ.get("QS_RUNTIME_DIR") or f"/run/user/{os.getuid()}"
    state = os.environ.get("XDG_STATE_HOME") or os.path.join(HOME, ".local/state")
    user_logs = [entry("runsvdir-user.log", "/tmp/runsvdir-user.log",
                       "every ~/.local/sv service, untagged; gone at reboot (/tmp)")]
    for p in sorted(glob.glob(os.path.join(HOME, ".local/sv/*/log/main/current"))):
        user_logs.append(entry(p.split("/")[-4], p, "its own log/ service"))
    groups = [
        {"name": "Session", "logs": river_logs(state) + user_logs},
        {"name": "Quickshell", "logs": qs_instances(runtime)},
        {"name": "System (socklog)", "logs": socklog()},
        {"name": "Login", "logs": [
            entry("greetd sessions", "/var/log/socklog/secure/current",
                  "secure/ + rotated, filtered: PAM session open/close", filt="greetd", history=True),
            entry("login stack", "/var/log/socklog/everything/current",
                  "everything/ + rotated: greetd, elogind, polkit, loginctl",
                  filt="greetd|elogind|polkit|loginctl", history=True),
            entry("tuigreet.log", "/tmp/tuigreet.log", "only written with tuigreet --debug"),
        ]},
        # A system service's own svlogd dir, readable without root (0755/0644)
        {"name": "System services", "logs": [
            entry("backup", "/var/log/backup/current",
                  "restic to the Mac's iCloud: one line per run (UTC); the Backups topic has the rest",
                  history=True),
        ]},
        {"name": "Apps", "logs": app_logs()},
        {"name": "Root only", "logs": [
            entry("dmesg.log", "/var/log/dmesg.log", "kernel ring buffer at boot; socklog kernel/ is readable",
                  root_cmd="sudo less /var/log/dmesg.log"),
            entry("cups", "/var/log/cups", "printing", kind="dir",
                  root_cmd="sudo ls -l /var/log/cups"),
        ]},
    ]
    groups = [g for g in groups if g["logs"]]
    json.dump({"generated": int(time.time()), "groups": groups,
               "login": {"greetd": greetd_config(), "sessions": sessions(state), **boot_facts(),
                         "powerRuleStaged": os.path.join(
                             HOME, ".config/system/etc/polkit-1/rules.d/50-greeter-power.rules")}},
              sys.stdout)


if __name__ == "__main__":
    main()
