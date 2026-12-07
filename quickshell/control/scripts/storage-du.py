#!/usr/bin/env python3
"""The biggest folders in ~ for the Control centre's Storage section
(2026-12-03), as JSON. A scan is `du -x -d1 -B1 ~` - disk usage, not apparent
size (what ncdu shows too; sparse VM images count as what they really take),
and -x stays on the root filesystem. It takes ~10 s over ~64 GB, so the
section runs it only on a click; the last result is cached with its time in
~/.cache/control-centre/storage-du.json and shown on the next open.
Tests: python3 -I test_storage_info.py (in this folder).

  usage: python3 -I storage-du.py            scan now, update the cache, print it
         python3 -I storage-du.py --cached   print the cache ({"entries": []} if none)
"""
import argparse, datetime, json, os, shutil, subprocess, sys, time


def cache_path():
    base = os.environ.get("XDG_CACHE_HOME") or os.path.join(os.path.expanduser("~"), ".cache")
    return os.path.join(base, "control-centre", "storage-du.json")


def parse_du(text, home):
    """`du -d1 -B1 HOME` lines ("BYTES<TAB>PATH") -> (total, [{path, bytes}])
    biggest first. HOME's own line is the total; files directly in HOME aren't
    listed by du -d1, so they are what the total leaves over ("files")."""
    total, entries = 0, []
    for line in text.splitlines():
        size, sep, path = line.partition("\t")
        if not sep or not size.isdigit():
            continue
        if path.rstrip("/") == home.rstrip("/"):
            total = int(size)
        else:
            entries.append({"path": path, "bytes": int(size)})
    entries.sort(key=lambda e: (-e["bytes"], e["path"]))
    return total, entries


def scan(home):
    cmd = ["du", "-x", "-d1", "-B1", "--", home]
    if not shutil.which("du"):
        return {"error": "du isn't installed (coreutils)", "entries": []}
    t0 = time.monotonic()
    p = subprocess.run(cmd, capture_output=True, text=True)
    total, entries = parse_du(p.stdout, home)
    # du exits 1 when some folders can't be read but still prints the rest.
    unreadable = sum(1 for l in p.stderr.splitlines() if "Permission denied" in l)
    if not entries and p.returncode != 0:
        return {"error": p.stderr.strip()[:300] or f"du exited {p.returncode}", "entries": []}
    files = total - sum(e["bytes"] for e in entries)
    return {
        "home": home,
        "time": datetime.datetime.now().astimezone().isoformat(timespec="seconds"),
        "seconds": round(time.monotonic() - t0, 1),
        "total": total,
        "files": max(files, 0),
        "unreadable": unreadable,
        "command": "du -x -d1 -B1 ~",
        "entries": entries,
    }


def write_cache(data, path):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    tmp = path + ".tmp"
    with open(tmp, "w") as f:
        json.dump(data, f)
    os.replace(tmp, path)   # atomic: a reader never sees half a file


def main(argv=None):
    ap = argparse.ArgumentParser()
    ap.add_argument("--cached", action="store_true")
    ap.add_argument("--home", default=os.path.expanduser("~"))
    ap.add_argument("--cache", default=cache_path())
    a = ap.parse_args(argv)
    if a.cached:
        try:
            with open(a.cache) as f:
                data = json.load(f)
        except (OSError, ValueError):
            data = {"entries": []}
    else:
        data = scan(a.home)
        if "error" not in data:
            try:
                write_cache(data, a.cache)
            except OSError as e:
                data["cacheError"] = str(e)
    json.dump(data, sys.stdout)
    print()


if __name__ == "__main__":
    main()
