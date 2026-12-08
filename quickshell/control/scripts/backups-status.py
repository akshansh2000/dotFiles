#!/usr/bin/env python3
"""Control centre, Backups section (2026-12-08): the laptop backup's state,
as JSON for sections/Backups.qml.

The backup (system/usr/local/libexec/backup/, runit service `backup`, run as
root) writes /var/lib/backup/status.json (0644, atomic, schema 1) on every
step. This adds what that file can't know about itself:

  state        result, except "interrupted" when the file says running but
               nothing holds /run/backup.lock (the run was killed)
  lock_pid     who holds the lock: found in /proc/locks, NEVER by taking the
               lock (even a quick test lock could collide with the scheduled start,
               and the backup would skip, thinking a run was going)
  quiet_s      during a run, seconds since `updated` last moved; the QML calls
               it stalled past 5 min in phase backup, 30 min in settle
  ages         *_s: seconds since started/finished/last_ok/updated/
               icloud_synced_at, and next_in_s until next_run
  mac          the Mac mini live, from `tailscale status --json` (the file's
               mac_reachable is only "at the last run"); the host comes from
               RESTIC_REPOSITORY in /etc/backup/env
  ages.last_prune_file_s  seconds since /var/lib/backup/last-prune changed
               (touched only by a SUCCESSFUL prune; a run prunes when it's
               missing or 6.5+ days old), absent while the file is missing
  next_run     the real next slot: `snooze -n` with the running snooze's
               own options (status.json's next_run is only rewritten after a
               good run, so it goes stale when the schedule changes or a run
               fails); falls back to the file's value
  waiting      snooze runs (the service is waiting for its next slot)
  runs         the log's last lines, newest first: one per run

Read-only, no root, stdlib only, run as `python3 -I`.
  backups-status.py [--status F] [--lock F] [--env F] [--log F] [--prune-file F]
Tests: python3 -I -B test_backups_status.py
"""
import argparse, json, os, re, subprocess, sys, time
from datetime import datetime

STATUS = "/var/lib/backup/status.json"
LOCK = "/run/backup.lock"
ENV = "/etc/backup/env"
LOG = "/var/log/backup/current"
PRUNE = "/var/lib/backup/last-prune"


def parse_time(s):
    """ISO-8601 with an offset (restic's has nanoseconds) -> epoch, or None."""
    if not isinstance(s, str) or not s:
        return None
    s = re.sub(r"(\.\d{6})\d+", r"\1", s.replace("Z", "+00:00"))
    try:
        return datetime.fromisoformat(s).timestamp()
    except ValueError:
        return None


def lock_holder(lock_path, locks_path="/proc/locks"):
    """PID holding any lock on lock_path, 0 if none, None if unknowable."""
    try:
        st = os.stat(lock_path)
    except FileNotFoundError:
        return 0
    except OSError:
        return None
    key = f"{os.major(st.st_dev):02x}:{os.minor(st.st_dev):02x}:{st.st_ino}"
    try:
        with open(locks_path) as f:
            for line in f:
                parts = line.split()
                # "71: FLOCK  ADVISORY  WRITE 5528 00:1f:13809 0 EOF"
                # (a blocked waiter adds "->" after the number)
                if "->" in parts:
                    continue
                if len(parts) >= 6 and parts[5] == key:
                    return int(parts[4]) if parts[4].isdigit() else -1
    except OSError:
        return None
    return 0


def repo_host(env_path):
    """sftp:user@HOST:/path in RESTIC_REPOSITORY -> HOST, else ""."""
    try:
        with open(env_path) as f:
            text = f.read()
    except OSError:
        return ""
    m = re.search(r"""^\s*(?:export\s+)?RESTIC_REPOSITORY=['"]?sftp:(?:[^@'"\s]+@)?([^:'"\s]+):""", text, re.M)
    return m.group(1) if m else ""


def mac_state(host, ts_json=None):
    out = {"host": host, "online": None, "last_seen": "", "error": ""}
    if not host:
        out["error"] = "no sftp host in RESTIC_REPOSITORY"
        return out
    if ts_json is None:
        try:
            p = subprocess.run(["tailscale", "status", "--json"], capture_output=True,
                               text=True, timeout=4)
            ts_json = p.stdout
        except FileNotFoundError:
            out["error"] = "tailscale isn't on PATH"
            return out
        except subprocess.TimeoutExpired:
            out["error"] = "tailscale status timed out"
            return out
    try:
        data = json.loads(ts_json)
    except ValueError:
        out["error"] = "tailscale status gave no JSON (is tailscaled running?)"
        return out
    if data.get("BackendState") not in (None, "Running"):
        out["error"] = f"tailscale is {data.get('BackendState')}"
        out["online"] = False
        return out
    want = host.rstrip(".").lower()
    for peer in (data.get("Peer") or {}).values():
        dns = (peer.get("DNSName") or "").rstrip(".").lower()
        if want in (dns, dns.split(".")[0], (peer.get("HostName") or "").lower()):
            out["online"] = bool(peer.get("Online"))
            out["last_seen"] = peer.get("LastSeen") or ""
            return out
    out["error"] = f"{host} isn't a peer in tailscale status"
    return out


def comms():
    names = set()
    for d in os.listdir("/proc"):
        if d.isdigit():
            try:
                with open(f"/proc/{d}/comm") as f:
                    names.add(f.read().strip())
            except OSError:
                pass
    return names


# snooze options that take a value (snooze 0.6: -nv are flags)
_SNOOZE_VALUE = set("tTRJsdmwDWHMS")


def snooze_options(argv):
    """snooze's argv -> its options, without the command (or None)."""
    out, i = [], 1
    while i < len(argv):
        a = argv[i]
        if not a.startswith("-") or len(a) < 2:
            break
        if a[1] in _SNOOZE_VALUE and len(a) == 2:
            if i + 1 >= len(argv):
                return None
            out += [a, argv[i + 1]]
            i += 2
        else:
            out.append(a)
            i += 1
    return out if i < len(argv) else None


def backup_snooze_argv():
    """argv of the snooze that runs the backup, or None."""
    for d in os.listdir("/proc"):
        if not d.isdigit():
            continue
        try:
            with open(f"/proc/{d}/cmdline", "rb") as f:
                argv = [x.decode(errors="replace") for x in f.read().split(b"\0") if x]
        except OSError:
            continue
        if argv and os.path.basename(argv[0]) == "snooze" and any(a.endswith("/backup") for a in argv):
            return argv
    return None


def next_slot(argv, run=subprocess.run):
    """`snooze -n OPTIONS` -> the first slot as ISO-8601 (+05:30), or ""."""
    opts = snooze_options(argv or [])
    if opts is None:
        return ""
    try:
        p = run(["snooze", "-n"] + [o for o in opts if o != "-n"], capture_output=True, text=True, timeout=4)
    except (OSError, subprocess.TimeoutExpired):
        return ""
    first = (p.stdout or "").split()
    if not first:
        return ""
    return re.sub(r"([+-]\d\d)(\d\d)$", r"\1:\2", first[0])


def log_runs(path, n=8):
    """svlogd -tt lines (UTC) -> [{time (epoch), text}], newest first."""
    try:
        with open(path, errors="replace") as f:
            lines = f.read().splitlines()[-200:]
    except OSError:
        return []
    out = []
    for line in reversed(lines):
        m = re.match(r"(\d{4}-\d\d-\d\d)_(\d\d:\d\d:\d\d)\.\d+ (.*)", line)
        if not m:
            continue
        t = datetime.fromisoformat(f"{m.group(1)}T{m.group(2)}+00:00").timestamp()
        out.append({"time": t, "text": m.group(3)})
        if len(out) >= n:
            break
    return out


def build(status_path, lock_path, env_path, log_path, now=None, locks_path="/proc/locks",
          ts_json=None, procs=None, prune_path=PRUNE, next_live=None):
    now = time.time() if now is None else now
    out = {"now": now, "status": None, "error": "", "state": "never", "lock_pid": None,
           "quiet_s": None, "ages": {}, "mac": {}, "waiting": None, "runs": []}
    try:
        with open(status_path) as f:
            st = json.load(f)
        if not isinstance(st, dict):
            raise ValueError("not an object")
        out["status"] = st
    except FileNotFoundError:
        st = None
    except (OSError, ValueError) as e:
        st = None
        out["error"] = f"can't read {status_path}: {e}"
        out["state"] = "unknown"

    pid = lock_holder(lock_path, locks_path)
    out["lock_pid"] = pid
    if st is not None:
        result = str(st.get("result") or "unknown")
        out["state"] = result
        if result == "running" and pid == 0:
            out["state"] = "interrupted"
        for key in ("started", "finished", "last_ok", "updated", "icloud_synced_at"):
            t = parse_time(st.get(key))
            if t is not None:
                out["ages"][key + "_s"] = round(now - t)
    if next_live is None:
        next_live = next_slot(backup_snooze_argv())
    out["next_run"] = next_live or (st or {}).get("next_run") or ""
    t = parse_time(out["next_run"])
    if t is not None:
        out["ages"]["next_in_s"] = round(t - now)
    if st is not None:
        if (result == "running" or pid) and "updated_s" in out["ages"]:
            out["quiet_s"] = out["ages"]["updated_s"]

    try:
        out["ages"]["last_prune_file_s"] = round(now - os.stat(prune_path).st_mtime)
    except OSError:
        pass
    out["mac"] = mac_state(repo_host(env_path), ts_json)
    out["waiting"] = "snooze" in (procs if procs is not None else comms())
    out["runs"] = log_runs(log_path)
    return out


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("--status", default=STATUS)
    ap.add_argument("--lock", default=LOCK)
    ap.add_argument("--env", default=ENV)
    ap.add_argument("--log", default=LOG)
    ap.add_argument("--prune-file", default=PRUNE)
    a = ap.parse_args()
    json.dump(build(a.status, a.lock, a.env, a.log, prune_path=a.prune_file), sys.stdout)
    print()


if __name__ == "__main__":
    main()
