#!/usr/bin/env python3
"""Control centre, Services section: runit state as JSON (2026-12-03).

Read-only. Two supervisor trees, read two different ways:

  user    ~/.local/sv/* (runsvdir started by river/init). Each service's
          supervise/ is ours, so its 20-byte `status` file is read directly -
          the same bytes `sv status` decodes - and supervise/ok is opened the
          way sv does to tell whether runsv is there at all.
  system  /var/service/* (runit's own runsvdir). supervise/ lives in
          /run/runit/supervise.NAME, mode 700 root, so `sv status` as the user
          fails ("unable to open supervise/ok: access denied"). Instead:
            - the runsv tree in /proc (cmdlines and parents are world-readable):
              `runsv NAME` alive = supervised; a child that isn't the log
              process (vlogger/svlogd) = the service is running, with its pid,
              user and start time;
            - the supervise dir's mtime (the dir itself can be stat'ed): runsv
              rewrites status there on every state change, so it is "last
              change" - and a recent one with no running child = restarting.
          Best-effort: a service that forks into the background, or one that
          runs outside runit (e.g. bus-activated), looks "down" here; a
          process with the service's name elsewhere is reported as `outside`.

Also: system/services.txt (written by system/update-lists.sh from
`ls /var/service`) against what is enabled now = drift.

  python3 -I services-status.py [--user-dir D] [--system-dir D] [--list F]
"""
import argparse, errno, json, os, struct, sys, time

TAI_OFFSET = (1 << 62) + 10       # runit's tai64 label: 2^62 + 10 leap seconds
STATES = {0: "down", 1: "run", 2: "finish"}
LOGGERS = {"vlogger", "svlogd", "logger", "socklog-log"}


def decode_status(raw, now=None):
    """runit's supervise/status (20 bytes): tai64n of the last change (12),
    pid (4, little endian), paused, want ('u'/'d'), got TERM, state."""
    if len(raw) < 20:
        return None
    now = time.time() if now is None else now
    secs = struct.unpack(">Q", raw[0:8])[0] - TAI_OFFSET
    pid = struct.unpack("<I", raw[12:16])[0]
    return {
        "state": STATES.get(raw[19], "unknown"),
        "pid": pid if raw[19] != 0 else 0,
        "since": max(0, int(now - secs)),
        "paused": raw[16] != 0,
        "want": {ord("u"): "up", ord("d"): "down"}.get(raw[17], ""),
        "term": raw[18] != 0,
    }


def runsv_alive(supervise):
    """What `sv` does: open supervise/ok for writing without blocking. ENXIO =
    no reader = runsv isn't running. Nothing is written."""
    try:
        fd = os.open(os.path.join(supervise, "ok"), os.O_WRONLY | os.O_NONBLOCK)
    except OSError as e:
        return {errno.ENXIO: False, errno.ENOENT: False}.get(e.errno, None)
    os.close(fd)
    return True


def own_log(svdir):
    """A log/ subservice writes with svlogd into a dir of its own; the usual
    one (and what .gitignore expects) is log/main/current."""
    logdir = os.path.join(svdir, "log")
    if not os.path.isdir(logdir):
        return ""
    for cand in ("main/current", "current"):
        p = os.path.join(logdir, cand)
        if os.path.isfile(p):
            return p
    try:
        for d in sorted(os.listdir(logdir)):
            p = os.path.join(logdir, d, "current")
            if os.path.isfile(p):
                return p
    except OSError:
        pass
    return logdir


def user_services(svroot, shared_log, now=None):
    out = []
    try:
        names = sorted(n for n in os.listdir(svroot)
                       if not n.startswith(".") and os.path.isdir(os.path.join(svroot, n)))
    except OSError:
        return None
    for name in names:
        d = os.path.join(svroot, name)
        sup = os.path.join(d, "supervise")
        item = {"name": name, "dir": d, "state": "unsupervised", "pid": 0, "since": -1,
                "want": "", "paused": False, "normallyDown": os.path.exists(os.path.join(d, "down")),
                "hasLog": os.path.isdir(os.path.join(d, "log")), "log": ""}
        item["log"] = own_log(d) or shared_log
        alive = runsv_alive(sup)
        if alive:
            try:
                with open(os.path.join(sup, "status"), "rb") as f:
                    st = decode_status(f.read(), now)
                if st:
                    item.update({k: st[k] for k in ("state", "pid", "since", "want", "paused")})
            except OSError:
                item["state"] = "unknown"
        elif alive is None:
            item["state"] = "unknown"
        out.append(item)
    return out


# ---- /proc -------------------------------------------------------------

def _btime():
    with open("/proc/stat") as f:
        for line in f:
            if line.startswith("btime "):
                return int(line.split()[1])
    return 0


def read_procs(proc="/proc"):
    """pid -> {ppid, argv, comm, uid, start}. Gone/unreadable pids are skipped."""
    hz = os.sysconf("SC_CLK_TCK")
    bt = _btime() if proc == "/proc" else 0
    procs = {}
    for e in os.listdir(proc):
        if not e.isdigit():
            continue
        base = os.path.join(proc, e)
        try:
            with open(base + "/stat") as f:
                stat = f.read()
            with open(base + "/cmdline", "rb") as f:
                argv = [a.decode(errors="replace") for a in f.read().split(b"\0") if a]
            uid = os.stat(base).st_uid
        except OSError:
            continue
        # comm is in parentheses and may contain spaces: split after the last ')'
        comm = stat[stat.index("(") + 1:stat.rindex(")")]
        rest = stat[stat.rindex(")") + 2:].split()
        procs[int(e)] = {"ppid": int(rest[1]), "argv": argv, "comm": comm, "uid": uid,
                         "start": bt + int(rest[19]) // hz}
    return procs


def _user(uid):
    try:
        import pwd
        return pwd.getpwuid(uid).pw_name
    except (KeyError, ImportError):
        return str(uid)


def _logger_names(svdir):
    """The log/run script's exec'd program (vlogger, svlogd, ...)."""
    names = set(LOGGERS)
    try:
        with open(os.path.join(svdir, "log", "run")) as f:
            for line in f:
                w = line.split()
                if w and w[0] == "exec" and len(w) > 1:
                    names.add(os.path.basename(w[1]))
    except OSError:
        pass
    return names


def system_services(svroot, procs, now=None):
    now = time.time() if now is None else now
    try:
        names = sorted(n for n in os.listdir(svroot) if not n.startswith("."))
    except OSError:
        return None
    runsv = {}   # name -> pid, for runsv processes whose parent is a root runsvdir
    for pid, p in procs.items():
        if p["argv"][:1] == ["runsv"] and len(p["argv"]) == 2 and p["uid"] == 0:
            parent = procs.get(p["ppid"])
            if parent and parent["argv"][:1] == ["runsvdir"] and parent["uid"] == 0:
                runsv[p["argv"][1]] = pid
    children = {}
    for pid, p in procs.items():
        children.setdefault(p["ppid"], []).append(pid)

    out = []
    for name in names:
        d = os.path.join(svroot, name)
        sup = os.path.realpath(os.path.join(d, "supervise"))
        item = {"name": name, "dir": d, "target": os.path.realpath(d), "state": "down",
                "pid": 0, "since": -1, "user": "", "cmd": "", "changed": -1,
                "normallyDown": os.path.exists(os.path.join(d, "down")),
                "logger": "", "outside": 0, "outsideCmd": ""}
        try:
            item["changed"] = max(0, int(now - os.stat(sup).st_mtime))
        except OSError:
            pass
        rpid = runsv.get(name)
        if rpid is None:
            item["state"] = "unsupervised"
        else:
            logs = _logger_names(d)
            mains = []
            for c in sorted(children.get(rpid, [])):
                argv0 = os.path.basename(procs[c]["argv"][0]) if procs[c]["argv"] else ""
                if argv0 in logs:
                    item["logger"] = " ".join(procs[c]["argv"])
                else:
                    mains.append(c)
            if mains:
                m = procs[mains[0]]
                item.update(state="run", pid=mains[0], since=max(0, int(now - m["start"])),
                            user=_user(m["uid"]), cmd=" ".join(m["argv"]))
            # No child, or a seconds-old one, right after a state change: runsv
            # is (re)starting it - once, or in a loop (a run script that exits).
            if 0 <= item["changed"] <= 5 and (not mains or item["since"] <= 5):
                item["state"] = "restarting"
        if item["state"] != "run" and not name.startswith("agetty-"):
            # The same program running outside runit (bus-activated, by hand)?
            for pid, p in sorted(procs.items()):
                if p["comm"].startswith(name[:15]) and pid not in children.get(rpid or -1, []):
                    item.update(outside=pid, outsideCmd=" ".join(p["argv"]) or p["comm"],
                                since=max(0, int(now - p["start"])), user=_user(p["uid"]))
                    break
        out.append(item)
    return out


def runsvdir_for(procs, svroot, now):
    real = os.path.realpath(svroot)
    for pid, p in sorted(procs.items()):
        if p["argv"][:1] == ["runsvdir"] and any(
                os.path.realpath(os.path.expanduser(a)) == real for a in p["argv"][1:]):
            return {"pid": pid, "since": max(0, int(now - p["start"]))}
    return {"pid": 0, "since": -1}


def drift(listfile, enabled):
    try:
        with open(listfile) as f:
            listed = [l.strip() for l in f if l.strip() and not l.startswith("#")]
    except OSError:
        return {"listFile": listfile, "ok": False, "notListed": [], "notEnabled": []}
    en = set(enabled)
    return {"listFile": listfile, "ok": True,
            "notListed": sorted(en - set(listed)), "notEnabled": sorted(set(listed) - en)}


def main(argv=None):
    home = os.path.expanduser("~")
    ap = argparse.ArgumentParser()
    ap.add_argument("--user-dir", default=os.path.join(home, ".local/sv"))
    ap.add_argument("--shared-log", default="/tmp/runsvdir-user.log")
    ap.add_argument("--system-dir", default="/var/service")
    ap.add_argument("--list", default=os.path.join(home, ".config/system/services.txt"))
    a = ap.parse_args(argv)
    now = time.time()
    procs = read_procs()
    users = user_services(a.user_dir, a.shared_log, now)
    systems = system_services(a.system_dir, procs, now)
    json.dump({
        "generated": int(now),
        "user": {"dir": a.user_dir, "services": users or [], "error": "" if users is not None
                 else f"cannot read {a.user_dir}", "sharedLog": a.shared_log,
                 "runsvdir": runsvdir_for(procs, a.user_dir, now)},
        "system": {"dir": a.system_dir, "services": systems or [], "error": "" if systems is not None
                   else f"cannot read {a.system_dir}",
                   "drift": drift(a.list, [s["name"] for s in systems or []])},
    }, sys.stdout)


if __name__ == "__main__":
    main()
