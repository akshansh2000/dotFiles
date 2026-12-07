#!/usr/bin/env python3
"""Control centre, Idle, lock & lid section: the state as JSON (2026-12-07).

Read-only; nothing here needs root or changes anything.

  ladder     the `timeout N "cmd" [resume "cmd"]` clauses of
             ~/.local/sv/swayidle/run, parsed with shlex (so a changed timeout
             shows as it really is), and the before-sleep / after-resume hooks
             of ~/.local/sv/swayidle-sleep/run.
  services   swayidle, swayidle-sleep, screensaver-inhibit: runit's 20-byte
             supervise/status, decoded by services-status.py's own functions.
  inhibit    who holds the ladder off. screensaver-inhibit.py has no query
             method (GetActive is "is a screensaver showing": always false), so
             its holders are rebuilt from its own log lines in the shared
             /tmp/runsvdir-user.log since its last start ("exported ...").
             Wayland idle inhibitors (mpv) are invisible from outside: river
             reports them to no one.
  keepAwake  idle-lock-keep-awake.py's pid file, if that holder is alive.
  screenOff  the one-shot swayidle's pid file (session menu / this section).
  logind     the lid / key policy elogind really uses (busctl get-property on
             login1, no root), the defaults (logind.conf's commented lines are
             the compile-time defaults, as the file says), and which keys the
             file or a drop-in sets - a set value that differs from the live
             one waits for an elogind restart (reboot). Plus lid/AC/dock now.
  sleep      /sys/power/mem_sleep (s2idle vs deep), swap vs RAM and resume= on
             the kernel command line (what hibernate would need).

  python3 -I idle-lock-status.py [--sv-dir D] [--log F] [--logind F] [--run-dir D]
"""
import argparse, importlib.util, json, os, re, shlex, subprocess, sys

sys.dont_write_bytecode = True

HOME = os.path.expanduser("~")
HERE = os.path.dirname(os.path.abspath(__file__))

# What the ladder's commands mean, by the script and argument they call.
LABELS = {
    ("idle.sh", "dim"): "dim the panel",
    ("idle.sh", "undim"): "brightness back",
    ("idle.sh", "off"): "panel + keyboard backlight off",
    ("idle.sh", "on"): "panel + keyboard back on",
    ("idle.sh", "kbd-restore"): "re-apply the keyboard backlight",
    ("lock.sh", ""): "lock (waylock)",
}

# login1 properties shown, with the logind.conf key each comes from.
LOGIND_KEYS = [
    ("HandleLidSwitch", "HandleLidSwitch"),
    ("HandleLidSwitchExternalPower", "HandleLidSwitchExternalPower"),
    ("HandleLidSwitchDocked", "HandleLidSwitchDocked"),
    ("HoldoffTimeoutUSec", "HoldoffTimeoutSec"),
    (None, "LidSwitchIgnoreInhibited"),     # elogind exports no property for it
    ("HandleSuspendKey", "HandleSuspendKey"),
    ("HandlePowerKey", "HandlePowerKey"),
    ("IdleAction", "IdleAction"),
]
LIVE_KEYS = ["LidClosed", "OnExternalPower", "Docked"]


def load_services_status():
    spec = importlib.util.spec_from_file_location("services_status", os.path.join(HERE, "services-status.py"))
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


def read(path, default=""):
    try:
        with open(path, errors="replace") as f:
            return f.read()
    except OSError:
        return default


def tilde(p):
    return "~" + p[len(HOME):] if p.startswith(HOME + "/") else p


def run(argv, timeout=3):
    try:
        r = subprocess.run(argv, capture_output=True, text=True, timeout=timeout)
        return r.returncode, r.stdout
    except (OSError, subprocess.TimeoutExpired):
        return 127, ""


# ---- the ladder --------------------------------------------------------------

def swayidle_args(text):
    """The words after `swayidle` on the run file's exec line (continuations
    joined, comments dropped), or None if there is no such line."""
    joined = re.sub(r"\\\n", " ", text)
    for line in joined.splitlines():
        s = line.strip()
        if s.startswith("#") or "swayidle" not in s:
            continue
        try:
            words = shlex.split(s, comments=True)
        except ValueError:
            return None
        if "swayidle" in words:
            return words[words.index("swayidle") + 1:]
    return None


def label(cmd):
    """'$HOME/.config/river/idle.sh dim' -> 'dim the panel' (or the command)."""
    parts = cmd.split()
    if not parts:
        return ""
    base = os.path.basename(parts[0])
    arg = parts[1] if len(parts) > 1 else ""
    return LABELS.get((base, arg), cmd)


def parse_ladder(text):
    """{steps: [{after, cmd, label, resume, resumeLabel}], hooks: [{event, cmd,
    label}], flags: [...], error}. `after` is seconds of idleness."""
    out = {"steps": [], "hooks": [], "flags": [], "error": ""}
    words = swayidle_args(text)
    if words is None:
        out["error"] = "no `swayidle` line found"
        return out
    i = 0
    while i < len(words):
        w = words[i]
        if w == "timeout" and i + 2 < len(words):
            try:
                secs = int(words[i + 1])
            except ValueError:
                out["error"] = f"timeout '{words[i + 1]}' is not a number"
                return out
            step = {"after": secs, "cmd": words[i + 2], "label": label(words[i + 2]), "resume": "", "resumeLabel": ""}
            i += 3
            if i + 1 < len(words) and words[i] == "resume":
                step["resume"] = words[i + 1]
                step["resumeLabel"] = label(words[i + 1])
                i += 2
            out["steps"].append(step)
        elif w in ("before-sleep", "after-resume", "lock", "unlock", "idlehint") and i + 1 < len(words):
            out["hooks"].append({"event": w, "cmd": words[i + 1], "label": label(words[i + 1])})
            i += 2
        elif w.startswith("-"):
            out["flags"].append(w)
            i += 1
        else:
            out["error"] = f"unexpected word '{w}'"
            return out
    out["steps"].sort(key=lambda s: s["after"])
    return out


# ---- inhibit holders from screensaver-inhibit's log -------------------------

_EXPORTED = re.compile(r"^exported org\.freedesktop\.ScreenSaver\b")
_INHIBIT = re.compile(r"^inhibit #(\d+) from (.*) \((.*)\) \[(\S+)\]$")
_UNINHIBIT = re.compile(r"^uninhibit #(\d+)\b")
_GONE = re.compile(r"^caller (\S+) disappeared\b")


def inhibit_holders(log_text):
    """Cookies still held, by replaying the service's log since its last
    start. None if the log never shows a start (rotated away / no log)."""
    held, started = {}, False
    for line in log_text.splitlines():
        line = line.rstrip()
        if _EXPORTED.match(line):
            held, started = {}, True
            continue
        m = _INHIBIT.match(line)
        if m:
            held[int(m.group(1))] = {"cookie": int(m.group(1)), "app": m.group(2), "reason": m.group(3), "sender": m.group(4)}
            continue
        m = _UNINHIBIT.match(line)
        if m:
            held.pop(int(m.group(1)), None)
            continue
        m = _GONE.match(line)
        if m:
            held = {c: h for c, h in held.items() if h["sender"] != m.group(1)}
    return sorted(held.values(), key=lambda h: h["cookie"]) if started else None


# ---- pid files ---------------------------------------------------------------

def pid_alive(pidfile, comm=None, needle=None):
    """The pid in `pidfile` if that process lives and (optionally) its comm is
    `comm` / its command line contains `needle` - a stale file's pid may have
    been reused. Else 0."""
    try:
        pid = int(read(pidfile).strip() or 0)
    except ValueError:
        return 0
    if pid <= 0:
        return 0
    if comm is not None and read(f"/proc/{pid}/comm").strip() != comm:
        return 0
    if needle is not None and needle not in read(f"/proc/{pid}/cmdline").replace("\0", " "):
        return 0
    return pid if os.path.exists(f"/proc/{pid}") else 0


def process_running(name):
    uid = os.getuid()
    try:
        pids = [p for p in os.listdir("/proc") if p.isdigit()]
    except OSError:
        return False
    for p in pids:
        try:
            if read(f"/proc/{p}/comm").strip() == name and os.stat(f"/proc/{p}").st_uid == uid:
                return True
        except OSError:
            continue
    return False


# ---- logind ------------------------------------------------------------------

def parse_logind_conf(text):
    """(defaults, set): commented `#Key=value` lines are the compile-time
    defaults; uncommented ones under [Login] are settings."""
    defaults, settings, section = {}, {}, ""
    for raw in text.splitlines():
        line = raw.strip()
        if line.startswith("[") and line.endswith("]"):
            section = line[1:-1]
            continue
        if section != "Login":
            continue
        m = re.match(r"^#\s*([A-Za-z]+)=(.*)$", line)
        if m:
            defaults.setdefault(m.group(1), m.group(2).strip())
            continue
        m = re.match(r"^([A-Za-z]+)\s*=\s*(.*)$", line)
        if m:
            settings[m.group(1)] = m.group(2).strip()
    return defaults, settings


def busctl_props(names):
    """{name: value} from login1, or None if busctl / elogind isn't reachable.
    One call for all; if that fails (an unknown property fails the whole
    call), one call each, keeping those that answer."""
    got = _busctl_get(names)
    if got is not None:
        return got
    got = {}
    for n in names:
        one = _busctl_get([n])
        if one:
            got.update(one)
    return got or None


def _busctl_get(names):
    code, out = run(["busctl", "--json=short", "get-property", "org.freedesktop.login1",
                     "/org/freedesktop/login1", "org.freedesktop.login1.Manager", *names])
    if code != 0:
        return None
    vals = []
    for line in out.splitlines():
        try:
            vals.append(json.loads(line)["data"])
        except (ValueError, KeyError):
            return None
    return dict(zip(names, vals)) if len(vals) == len(names) else None


def busctl_inhibitors():
    code, out = run(["busctl", "--json=short", "call", "org.freedesktop.login1", "/org/freedesktop/login1",
                     "org.freedesktop.login1.Manager", "ListInhibitors"])
    if code != 0:
        return None
    try:
        rows = json.loads(out)["data"][0]
    except (ValueError, KeyError, IndexError):
        return None
    return [{"what": r[0], "who": r[1], "why": r[2], "mode": r[3], "pid": r[5]} for r in rows]


def fmt_value(prop, v):
    if prop == "HoldoffTimeoutUSec":
        return f"{int(v) // 1000000}s"
    if isinstance(v, bool):
        return "yes" if v else "no"
    return str(v)


def logind(conf_path, dropin_dir, props):
    defaults, settings = parse_logind_conf(read(conf_path))
    dropins = []
    try:
        for name in sorted(os.listdir(dropin_dir)):
            if name.endswith(".conf"):
                p = os.path.join(dropin_dir, name)
                dropins.append(p)
                settings.update(parse_logind_conf(read(p))[1])
    except OSError:
        pass
    norm = lambda s: s.strip().lower()
    rows = []
    for prop, key in LOGIND_KEYS:
        live = fmt_value(prop, props[prop]) if prop and props and prop in props else ""
        dflt = defaults.get(key, "")
        # an unset HandleLidSwitchExternalPower follows HandleLidSwitch
        if key == "HandleLidSwitchExternalPower" and dflt == "":
            dflt = defaults.get("HandleLidSwitch", "")
        setv = settings.get(key, "")
        rows.append({
            "key": key, "live": live, "default": dflt, "set": setv,
            "changed": setv != "" and norm(setv) != norm(dflt),
            # set in the file but elogind still runs with something else
            "pending": setv != "" and live != "" and norm(setv) != norm(live),
        })
    live = {k: props.get(k) for k in LIVE_KEYS} if props else {}
    # Which rule elogind would apply to a lid close right now.
    by = {r["key"]: r["live"] for r in rows}
    if not props:
        rule = ""
    elif live.get("Docked"):
        rule = "HandleLidSwitchDocked"
    elif live.get("OnExternalPower"):
        rule = "HandleLidSwitchExternalPower"
    else:
        rule = "HandleLidSwitch"
    return {"conf": conf_path, "dropins": dropins, "settings": rows, "live": live,
            "lidRule": rule, "lidAction": by.get(rule, "")}


# ---- sleep -------------------------------------------------------------------

def sleep_state(sys_power, proc):
    mem = read(os.path.join(sys_power, "mem_sleep")).split()
    current = next((m.strip("[]") for m in mem if m.startswith("[")), "")
    swap = 0
    for line in read(os.path.join(proc, "swaps")).splitlines()[1:]:
        f = line.split()
        if len(f) >= 3 and f[2].isdigit():
            swap += int(f[2]) * 1024
    m = re.search(r"^MemTotal:\s+(\d+) kB", read(os.path.join(proc, "meminfo")), re.M)
    ram = int(m.group(1)) * 1024 if m else 0
    cmdline = read(os.path.join(proc, "cmdline")).split()
    return {
        "memSleep": [x.strip("[]") for x in mem], "current": current,
        "states": read(os.path.join(sys_power, "state")).split(),
        "swap": swap, "ram": ram,
        "resume": any(w.startswith("resume=") for w in cmdline),
    }


# ---- outputs (for river's lid.sh view) --------------------------------------

def external_outputs():
    """Enabled outputs other than eDP, as lid.sh counts them; -1 if unknown."""
    code, out = run(["wlr-randr", "--json"])
    if code != 0:
        return -1
    try:
        return sum(1 for o in json.loads(out) if o.get("enabled") and not o.get("name", "").startswith("eDP"))
    except (ValueError, AttributeError):
        return -1


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--sv-dir", default=os.path.join(HOME, ".local/sv"))
    ap.add_argument("--log", default="/tmp/runsvdir-user.log")
    ap.add_argument("--logind", default="/etc/elogind/logind.conf")
    ap.add_argument("--run-dir", default=os.environ.get("XDG_RUNTIME_DIR") or "/tmp")
    ap.add_argument("--sys-power", default="/sys/power")
    ap.add_argument("--proc", default="/proc")
    a = ap.parse_args()

    ss = load_services_status()
    services = {}
    for name in ("swayidle", "swayidle-sleep", "screensaver-inhibit"):
        d = os.path.join(a.sv_dir, name)
        st = None
        if os.path.isdir(d):
            alive = ss.runsv_alive(os.path.join(d, "supervise"))
            raw = b""
            try:
                with open(os.path.join(d, "supervise", "status"), "rb") as f:
                    raw = f.read()
            except OSError:
                pass
            st = ss.decode_status(raw) if alive else None
        services[name] = {
            "exists": os.path.isdir(d), "dir": tilde(d),
            "state": st["state"] if st else ("unsupervised" if os.path.isdir(d) else "missing"),
            "since": st["since"] if st else 0, "pid": st["pid"] if st else 0,
            "want": st["want"] if st else "",
        }

    ladder_file = os.path.join(a.sv_dir, "swayidle", "run")
    sleep_file = os.path.join(a.sv_dir, "swayidle-sleep", "run")
    ladder = parse_ladder(read(ladder_file))
    ladder["file"] = ladder_file
    hooks = parse_ladder(read(sleep_file))
    hooks["file"] = sleep_file

    holders = inhibit_holders(read(a.log))
    paused = services["swayidle"]["state"] == "down" and services["screensaver-inhibit"]["state"] == "run"

    props = busctl_props([p for p, _ in LOGIND_KEYS if p] + LIVE_KEYS)
    lg = logind(a.logind, a.logind + ".d", props)
    lg["reachable"] = props is not None
    lg["inhibitors"] = busctl_inhibitors() or []

    ac = read("/sys/class/power_supply/AC0/online").strip()
    out = {
        "ladder": ladder,
        "sleepHooks": hooks,
        "services": services,
        "inhibit": {
            "paused": paused,
            "holders": holders or [],
            "logKnown": holders is not None,
            "log": a.log,
        },
        "keepAwake": pid_alive(os.path.join(a.run_dir, "control-keep-awake.pid"), needle="idle-lock-keep-awake.py"),
        "screenOff": pid_alive(os.path.join(a.run_dir, "screen-off.pid"), comm="swayidle"),
        "locked": process_running("waylock"),
        "logind": lg,
        "sleep": sleep_state(a.sys_power, a.proc),
        "power": {"ac": ac == "1" if ac else None, "external": external_outputs()},
    }
    json.dump(out, sys.stdout)
    print()


if __name__ == "__main__":
    main()
