#!/usr/bin/env python3
"""Control centre, Overview section (2026-12-03): the system at a glance and
the rolled-up health checks, as JSON for sections/Overview.qml.

  overview-status.py glance [--root R]
      Facts that help you orient: host, kernel, uptime, session, memory,
      disk, battery, and the dotfiles repo's git state. Read from /proc and
      /sys plus three cheap commands (river -version, git status, git log).

  overview-status.py checks [--root R] [--sv-dir D] JSON
      Runs every topic's `checks:` front matter, given as a JSON list of
      {topic, type, value} (the QML takes them from the Topics service, so
      there's one reader of the docs). Prints one result per check, in order:
      {topic, type, value, state: ok|fail|unknown, detail, command}.
        sv: NAME    user runit service ~/.local/sv/NAME is up (`sv status`)
        path: P     P exists (relative to --root, ~/..., or absolute)
        proc: NAME  a process named NAME runs (/proc/*/comm, so 15 chars at
                    most). For system daemons: /var/service/*/supervise is
                    root's, so `sv status` can't tell (2026-12-07)
        enabled: NAME  system service NAME is enabled (/var/service/NAME)
        pkg: NAME   package NAME is installed (`xbps-query NAME`)
        fresh: P AGE  P was modified less than AGE ago (AGE = N[mhd]; P by
                    the same rules as path:). For "a job last succeeded
                    recently": the backup touches /var/lib/backup/last-ok
                    on every good run (2026-12-08)
      A check type this script doesn't know is reported as state "unknown",
      never an error, so a new kind in one doc can't break the panel.

Read-only: it never starts, stops or writes anything. Stdlib only, run as
`python3 -I`. Tests: python3 -I -B test_overview_status.py
"""
import argparse, json, os, re, subprocess, sys, time
from concurrent.futures import ThreadPoolExecutor

HOME = os.path.expanduser("~")
DEFAULT_ROOT = os.path.normpath(os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..", ".."))
TIMEOUT = 5


def tilde(path):
    return "~" + path[len(HOME):] if path == HOME or path.startswith(HOME + "/") else path


def human_seconds(s):
    """349770 -> '4 d 1 h'; the two biggest units, like `uptime -p` but short."""
    s = max(0, int(s))
    d, h, m = s // 86400, s % 86400 // 3600, s % 3600 // 60
    if d:
        return f"{d} d {h} h" if h else f"{d} d"
    if h:
        return f"{h} h {m} min" if m else f"{h} h"
    if m:
        return f"{m} min"
    return f"{s} s"


def gib_pair(used, total):
    """'6.5 / 15.0 GiB'; whole GiB once the total reaches 100 ('83 / 168 GiB')."""
    fmt = "{:.1f}" if total / 2**30 < 100 else "{:.0f}"
    return f"{fmt.format(used / 2**30)} / {fmt.format(total / 2**30)} GiB"


def run(cmd, cwd=None):
    """(exit code, stdout+stderr stripped); 127 if the program is missing."""
    try:
        p = subprocess.run(cmd, cwd=cwd, capture_output=True, text=True, timeout=TIMEOUT)
        return p.returncode, (p.stdout + p.stderr).strip()
    except FileNotFoundError:
        return 127, f"{cmd[0]}: not found"
    except subprocess.TimeoutExpired:
        return 124, f"{cmd[0]}: no answer in {TIMEOUT} s"


def read(path, default=""):
    try:
        with open(path) as f:
            return f.read().strip()
    except OSError:
        return default


# ---- checks ----------------------------------------------------------------

_SV_RUN = re.compile(r"^run: [^:]+: \(pid \d+\) (\d+)s")


def classify_sv(line):
    """(ok, detail) from one `sv status` line. Only `run:` counts as up:
    `down:`, `finish:` (between restarts) and `fail:`/`warning:` (no runsv
    watching it) all fail and show the whole line."""
    m = _SV_RUN.match(line)
    if m:
        return True, "up " + human_seconds(int(m.group(1)))
    if line.startswith("run:"):
        return True, "up"
    return False, line or "sv printed nothing"


def check_sv(name, sv_dir):
    disp = tilde(os.path.join(sv_dir, name))
    command = f"sv status {disp}"
    if not re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9._@-]*", name or ""):
        return "fail", f"not a service name: '{name}'", command
    path = os.path.join(sv_dir, name)
    if not os.path.isdir(path):
        return "fail", f"no service: {disp} doesn't exist", command
    code, out = run(["sv", "status", path])
    if code == 127:
        return "unknown", "runit's sv isn't on PATH", command
    line = out.splitlines()[0] if out else ""
    ok, detail = classify_sv(tilde_all(line))
    return ("ok" if ok else "fail"), detail, command


def tilde_all(text):
    return text.replace(HOME + "/", "~/")


def full_path(path, root):
    """Same rule as topics.py: ~ expands, absolute stays, else under root."""
    if path.startswith("~"):
        full = os.path.expanduser(path)
    elif os.path.isabs(path):
        full = path
    else:
        full = os.path.join(root, path)
    return os.path.normpath(full)


def check_path(path, root):
    if not path:
        return "fail", "empty path", "test -e ''"
    full = full_path(path, root)
    disp = tilde(full)
    command = f"test -e {disp}"
    if os.path.exists(full):
        return "ok", "exists", command
    if os.path.islink(full):
        return "fail", f"dangling link: {disp} -> {os.readlink(full)}", command
    return "fail", f"missing: {disp}", command


_NAME = re.compile(r"[A-Za-z0-9][A-Za-z0-9._@+-]*")


def check_proc(name, procs):
    command = f"pgrep -x {name}"
    if not _NAME.fullmatch(name or ""):
        return "fail", f"not a process name: '{name}'", command
    # The kernel keeps 15 chars of a name in comm (TASK_COMM_LEN 16).
    pids = sorted(procs.get(name[:15], []))
    if pids:
        shown = ", ".join(map(str, pids[:3])) + (" …" if len(pids) > 3 else "")
        return "ok", f"running (pid {shown})", command
    return "fail", f"no process named {name}", command


def check_enabled(name, service_dir):
    target = os.path.join(service_dir, name or "")
    command = f"test -e {target}"
    if not _NAME.fullmatch(name or ""):
        return "fail", f"not a service name: '{name}'", command
    if os.path.exists(target):
        link = os.path.realpath(target)
        return "ok", "enabled" + (f" → {link}" if link != target else ""), command
    if os.path.islink(target):
        return "fail", f"dangling link: {target} -> {os.readlink(target)}", command
    return "fail", f"not enabled: {target} doesn't exist", command


def check_pkg(name):
    command = f"xbps-query {name}"
    if not _NAME.fullmatch(name or ""):
        return "fail", f"not a package name: '{name}'", command
    code, out = run(["xbps-query", "-p", "pkgver", name])
    if code == 127:
        return "unknown", "xbps-query isn't on PATH", command
    if code == 0 and out:
        return "ok", "installed: " + out.splitlines()[0], command
    return "fail", "not installed", command


_AGE = re.compile(r"([0-9]+)([mhd])")
_UNIT = {"m": 60, "h": 3600, "d": 86400}


def check_fresh(value, root, now=None):
    parts = (value or "").split()
    command = "stat -c %y " + (tilde(full_path(parts[0], root)) if parts else "''")
    if len(parts) != 2 or not _AGE.fullmatch(parts[1]):
        return "fail", f"expected 'PATH AGE' (AGE like 30m, 48h, 7d), got '{value}'", command
    full = full_path(parts[0], root)
    m = _AGE.fullmatch(parts[1])
    limit = int(m.group(1)) * _UNIT[m.group(2)]
    try:
        mtime = os.stat(full).st_mtime
    except FileNotFoundError:
        return "fail", f"missing: {tilde(full)}", command
    except OSError as e:
        return "unknown", f"can't stat {tilde(full)}: {e.strerror}", command
    age = (time.time() if now is None else now) - mtime
    when = time.strftime("%d %b %H:%M", time.localtime(mtime))
    # In the future = the clock is (or was) wrong, e.g. the RTC reset to 2023
    # after the battery ran flat in suspend: never call that fresh. 5 min of
    # slack for clock adjustments.
    if age < -300:
        return "fail", f"modified in the future ({when}, {human_seconds(-age)} ahead): is the clock wrong?", command
    if age <= limit:
        return "ok", f"{human_seconds(max(age, 0))} old (limit {parts[1]}), {when}", command
    return "fail", f"stale: {human_seconds(age)} old, limit {parts[1]} (last {when})", command


def run_check(item, root, sv_dir, service_dir="/var/service", procs=None):
    kind, value = str(item.get("type", "")), str(item.get("value", ""))
    try:
        if kind == "sv":
            state, detail, command = check_sv(value, sv_dir)
        elif kind == "path":
            state, detail, command = check_path(value, root)
        elif kind == "proc":
            state, detail, command = check_proc(value, procs if procs is not None else processes())
        elif kind == "enabled":
            state, detail, command = check_enabled(value, service_dir)
        elif kind == "pkg":
            state, detail, command = check_pkg(value)
        elif kind == "fresh":
            state, detail, command = check_fresh(value, root)
        else:
            state, detail, command = "unknown", f"unknown check type '{kind}'", ""
    except Exception as e:  # one odd check must not sink the others
        state, detail, command = "unknown", f"check crashed: {e}", ""
    return {"topic": item.get("topic", ""), "type": kind, "value": value,
            "state": state, "detail": detail, "command": command}


def run_checks(items, root, sv_dir, service_dir="/var/service"):
    if not items:
        return []
    # One /proc scan for every proc: check, not one each.
    procs = processes() if any(isinstance(it, dict) and it.get("type") == "proc" for it in items) else {}
    with ThreadPoolExecutor(max_workers=min(8, len(items))) as pool:
        return list(pool.map(lambda it: run_check(it, root, sv_dir, service_dir, procs), items))


# ---- glance ------------------------------------------------------------------

def processes():
    """{comm: [pid, ...]} for every process we can see."""
    out = {}
    for d in os.listdir("/proc"):
        if d.isdigit():
            comm = read(f"/proc/{d}/comm")
            if comm:
                out.setdefault(comm, []).append(int(d))
    return out


def os_name():
    for line in read("/etc/os-release").splitlines():
        if line.startswith("PRETTY_NAME="):
            return line.split("=", 1)[1].strip().strip('"')
    return "Linux"


def meminfo():
    vals = {}
    for line in read("/proc/meminfo").splitlines():
        k, _, v = line.partition(":")
        if v.strip().endswith("kB"):
            vals[k] = int(v.split()[0]) * 1024
    return vals.get("MemTotal", 0), vals.get("MemAvailable", 0)


def fstype(mount):
    kind = ""
    for line in read("/proc/mounts").splitlines():   # the last mount on a point wins
        f = line.split()
        if len(f) > 2 and f[1] == mount:
            kind = f[2]
    return kind


def tone_used(pct):
    return "bad" if pct >= 97 else "warn" if pct >= 90 else ""


def session_tile(procs):
    river = procs.get("river", [])
    if not river:
        return {"label": "Session", "value": "river not running", "sub": "", "tone": "bad"}
    code, out = run(["river", "-version"])
    version = out.splitlines()[0] if code == 0 and out else ""
    if "wideriver" in procs:
        layout, tone = "wideriver layout", ""
    elif "rivertile" in procs:
        layout, tone = "rivertile (fallback)", "warn"
    else:
        layout, tone = "no layout generator", "warn"
    return {"label": "Session", "value": ("river " + version).strip(), "sub": layout, "tone": tone}


def battery_tile(ps="/sys/class/power_supply"):
    try:
        bats = sorted(d for d in os.listdir(ps) if d.startswith("BAT"))
    except OSError:
        bats = []
    if not bats:
        return None
    cap = read(f"{ps}/{bats[0]}/capacity")
    if not cap.isdigit():
        return None
    pct = int(cap)
    acs = [d for d in os.listdir(ps) if read(f"{ps}/{d}/type") == "Mains"]
    on_ac = any(read(f"{ps}/{d}/online") == "1" for d in acs)
    # On AC, BAT0/status says "Not charging" at the charge limit; say "on AC".
    status = read(f"{ps}/{bats[0]}/status")
    sub = ("charging" if status == "Charging" else "on AC") if on_ac else "on battery"
    tone = "" if on_ac else ("bad" if pct <= 7 else "warn" if pct <= 20 else "")
    return {"label": "Battery", "value": f"{pct}%", "sub": sub, "tone": tone}


def parse_branch(line):
    """'## main...origin/main [ahead 1, behind 2]' -> (branch, upstream, ahead, behind)."""
    line = line[3:] if line.startswith("## ") else line
    m = re.match(r"^(No commits yet on |Initial commit on )?(.+?)(?:\.\.\.(\S+))?(?: \[(.*)\])?$", line)
    if not m:
        return line, "", 0, 0
    branch, upstream, extra = m.group(2), m.group(3) or "", m.group(4) or ""
    ahead = re.search(r"ahead (\d+)", extra)
    behind = re.search(r"behind (\d+)", extra)
    return branch, upstream, int(ahead.group(1)) if ahead else 0, int(behind.group(1)) if behind else 0


def git_state(root):
    code, out = run(["git", "-C", root, "status", "--porcelain=v1", "--branch"])
    if code == 127:
        return {"error": "git isn't installed"}
    if code != 0:
        return {"error": tilde_all(out.splitlines()[0] if out else f"git status exit {code}")}
    lines = out.splitlines()
    branch, upstream, ahead, behind = parse_branch(lines[0] if lines else "")
    changed = [l for l in lines[1:] if l.strip()]
    res = {"root": tilde(root), "branch": branch, "upstream": upstream, "ahead": ahead, "behind": behind,
           "changed": len(changed), "untracked": sum(1 for l in changed if l.startswith("??"))}
    code, out = run(["git", "-C", root, "log", "-1", "--format=%h%x00%s%x00%ct"])
    if code == 0 and out.count("\0") == 2:
        h, subject, ct = out.split("\0")
        res.update(last_hash=h, last_subject=subject, last_age=human_seconds(time.time() - int(ct)) + " ago")
    return res


def glance(root):
    up = float(read("/proc/uptime", "0").split()[0])
    boot = time.time() - up
    total, avail = meminfo()
    st = os.statvfs("/")
    d_total, d_free = st.f_blocks * st.f_frsize, st.f_bavail * st.f_frsize
    d_used = d_total - d_free
    procs = processes()
    mem_pct = round((total - avail) / total * 100) if total else 0
    disk_pct = round(d_used / d_total * 100) if d_total else 0
    tiles = [
        {"label": "Host", "value": read("/proc/sys/kernel/hostname") or os.uname().nodename,
         "sub": os_name(), "tone": ""},
        {"label": "Kernel", "value": read("/proc/sys/kernel/osrelease") or os.uname().release,
         "sub": os.uname().machine, "tone": ""},
        {"label": "Uptime", "value": human_seconds(up),
         "sub": "since " + time.strftime("%b %-d %H:%M", time.localtime(boot)), "tone": ""},
        session_tile(procs),
        {"label": "Memory", "value": gib_pair(total - avail, total),
         "sub": f"{mem_pct}% in use", "tone": tone_used(mem_pct)},
        {"label": "Disk /", "value": gib_pair(d_used, d_total),
         "sub": f"{disk_pct}% used · {fstype('/') or '?'}", "tone": tone_used(disk_pct)},
    ]
    bat = battery_tile()
    if bat:
        tiles.append(bat)
    return {"tiles": tiles, "git": git_state(root),
            "generated": time.strftime("%H:%M:%S")}


def main(argv):
    ap = argparse.ArgumentParser(description="Control centre Overview: glance + health checks as JSON")
    ap.add_argument("mode", choices=["glance", "checks"])
    ap.add_argument("items", nargs="?", default="[]", help="checks: JSON list of {topic, type, value}")
    ap.add_argument("--root", default=DEFAULT_ROOT)
    ap.add_argument("--sv-dir", default=os.path.join(HOME, ".local", "sv"))
    a = ap.parse_args(argv)
    if a.mode == "glance":
        out = glance(a.root)
    else:
        try:
            items = json.loads(a.items)
            if not isinstance(items, list):
                raise ValueError("expected a JSON list")
        except ValueError as e:
            print(json.dumps({"error": f"bad checks JSON: {e}"}))
            return 2
        out = {"results": run_checks([i for i in items if isinstance(i, dict)], a.root, a.sv_dir)}
    json.dump(out, sys.stdout)
    sys.stdout.write("\n")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
