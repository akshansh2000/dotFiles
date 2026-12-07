#!/usr/bin/env python3
"""Control centre, Packages & system files section (2026-12-03): package
drift and staged-file drift, as JSON for sections/Packages.qml.

  packages-state.py packages [--system DIR]
      system/packages.txt vs what xbps says was installed explicitly
      (`xbps-query -m`): "installed, not listed" and "listed, not
      installed". Plus the totals and the pending updates from
      `xbps-install -nu`. (services.txt vs /var/service lives in the
      Services section since 2026-12-07: scripts/services-status.py.)

  packages-state.py files [--system DIR] [--root /] [--pkgdb D]
      Every staged file (system/etc/..., system/usr/...) vs its live copy:
      same | differs | missing | unreadable, and whether the live mode is
      the 644/755 root:root that install.sh sets. Then the reverse question,
      for /etc only: package-owned files whose contents no longer match the
      package's sha256 (from xbps's own file lists), and files no package
      owns - each one that isn't staged.

Read-only and needs no root: `xbps-install -nu` without -S only reads the
repo index already on disk (no network, no lock; measured 0.6 s as a user,
2026-12-03). Nothing is installed, removed or copied; the QML shows the
command for that and the user runs it. Stdlib only, run as `python3 -I`.
Tests: python3 -I -B test_packages_state.py
"""
import argparse, glob, grp, hashlib, json, os, plistlib, pwd, re, stat, subprocess, sys, time

DEFAULT_SYSTEM = os.path.normpath(os.path.join(
    os.path.dirname(os.path.abspath(__file__)), "..", "..", "..", "system"))
TIMEOUT = 20

# Files in /etc that differ from the package default (or that no package
# owns) on every installed system: the machine's identity, its accounts and
# things daemons rewrite at runtime. Shown apart as "machine state", not as
# drift. [2026-12-03: picked from this machine's real list.]
MACHINE_STATE = {
    "/etc/fstab", "/etc/hostname", "/etc/hosts", "/etc/passwd", "/etc/group",
    "/etc/shadow", "/etc/gshadow", "/etc/subuid", "/etc/subgid", "/etc/shells",
    "/etc/adjtime", "/etc/resolv.conf", "/etc/machine-id", "/etc/localtime",
    "/etc/printcap", "/etc/cups/subscriptions.conf",
}
# Files no package owns that tools generate - never hand edits. Not shown.
GENERATED_PREFIXES = ("/etc/ssl/certs/", "/etc/ssh/ssh_host_")
GENERATED = {"/etc/ld.so.cache", "/etc/udev/hwdb.bin", "/etc/.pwd.lock"}
# Backups tools leave next to a file (shadow-, passwd.OLD, cups' .O copies).
BACKUP_RE = re.compile(r"(-|\.O|\.OLD|\.old|\.bak|~)$")
# xbps keeps a changed config file on update and writes the new default
# beside it as FILE.new-VERSION: a merge waiting to be looked at.
NEWDEFAULT_RE = re.compile(r"\.new-[^/]+_\d+$")


# ---------------------------------------------------------------- helpers

def pkgname(pkgver):
    """'font-hack-ttf-3.003_2' -> 'font-hack-ttf' (what xbps-uhelper
    getpkgname does): drop the last '-VERSION_REVISION'."""
    m = re.match(r"^(.+)-[^-]+_\d+$", pkgver.strip())
    return m.group(1) if m else pkgver.strip()


def read_list(text):
    """packages.txt / services.txt: one name per line; blanks and # comments
    are ignored, so a hand-annotated list still parses."""
    out = []
    for line in text.splitlines():
        line = line.split("#", 1)[0].strip()
        if line:
            out.append(line)
    return out


def drift(listed, actual):
    """(in actual but not listed, listed but not in actual), each sorted
    case-insensitively like the list file."""
    ls, ac = set(listed), set(actual)
    key = str.lower
    return sorted(ac - ls, key=key), sorted(ls - ac, key=key)


def run(cmd):
    """(rc, stdout, stderr); rc None when the program isn't there."""
    try:
        p = subprocess.run(cmd, capture_output=True, text=True, timeout=TIMEOUT)
        return p.returncode, p.stdout, p.stderr
    except FileNotFoundError:
        return None, "", f"{cmd[0]} not found"
    except subprocess.TimeoutExpired:
        return -1, "", f"{cmd[0]} took more than {TIMEOUT} s"


def parse_updates(text):
    """`xbps-install -nu` lines: PKGVER ACTION ARCH REPO INSTALLED_SIZE
    DOWNLOAD_SIZE. Anything else (warnings) is skipped."""
    items = []
    for line in text.splitlines():
        f = line.split()
        if len(f) < 4 or f[1] not in ("install", "update", "remove", "reinstall", "configure", "hold"):
            continue
        name = pkgname(f[0])
        dl = int(f[5]) if len(f) > 5 and f[5].isdigit() else 0
        items.append({"name": name, "version": f[0][len(name) + 1:], "action": f[1], "download": dl})
    return items


# ---------------------------------------------------------------- packages

def packages(system, pkgdb):
    out = {"system": system, "errors": []}

    try:
        with open(os.path.join(system, "packages.txt")) as f:
            listed = read_list(f.read())
    except OSError as e:
        listed = None
        out["errors"].append(f"can't read packages.txt: {e.strerror}")

    rc, so, se = run(["xbps-query", "-m"])
    manual = [pkgname(l) for l in so.splitlines() if l.strip()] if rc == 0 else None
    if manual is None:
        out["errors"].append("xbps-query -m failed: " + (se.strip() or f"exit {rc}"))

    rc, so, _ = run(["xbps-query", "-l"])
    out["installedCount"] = len([l for l in so.splitlines() if l.strip()]) if rc == 0 else -1
    out["manualCount"] = len(manual) if manual is not None else -1
    out["listedCount"] = len(listed) if listed is not None else -1
    if listed is not None and manual is not None:
        out["notListed"], out["notInstalled"] = drift(listed, manual)
    else:
        out["notListed"], out["notInstalled"] = [], []

    # Pending updates against the index on disk; `sudo xbps-install -S`
    # refreshes that index, so show how old it is.
    up = {"items": [], "downloadBytes": 0, "indexTime": None, "error": ""}
    rc, so, se = run(["xbps-install", "-nu"])
    if rc is None or (rc != 0 and not so.strip()):
        # e.g. "The 'xbps' package must be updated" - say it as xbps does.
        up["error"] = se.strip().splitlines()[-1] if se.strip() else f"xbps-install -nu: exit {rc}"
    up["items"] = parse_updates(so)
    up["downloadBytes"] = sum(i["download"] for i in up["items"])
    idx = glob.glob(os.path.join(pkgdb, "*", "*-repodata"))
    if idx:
        up["indexTime"] = int(max(os.path.getmtime(p) for p in idx))
    out["updates"] = up
    return out


# ---------------------------------------------------------------- files

def _owner(st):
    try:
        u = pwd.getpwuid(st.st_uid).pw_name
    except KeyError:
        u = str(st.st_uid)
    try:
        g = grp.getgrgid(st.st_gid).gr_name
    except KeyError:
        g = str(st.st_gid)
    return f"{u}:{g}"


def staged_files(system):
    """Staged paths relative to system/ ('etc/iwd/main.conf'): every file
    below a subfolder (the top level holds the scripts and lists)."""
    rels = []
    for top in sorted(os.listdir(system)):
        d = os.path.join(system, top)
        if not os.path.isdir(d) or top.startswith("."):
            continue
        for dp, dns, fns in os.walk(d):
            dns.sort()
            for fn in sorted(fns):
                rels.append(os.path.relpath(os.path.join(dp, fn), system))
    return rels


def _same(a, b):
    with open(a, "rb") as fa, open(b, "rb") as fb:
        while True:
            x, y = fa.read(65536), fb.read(65536)
            if x != y:
                return False
            if not x:
                return True


def compare(system, rel, root="/"):
    """One staged file vs root/rel, judged the way install.sh's status
    listing does (an unsearchable folder or an unreadable file = we can't
    tell without sudo)."""
    staged = os.path.join(system, rel)
    live = os.path.join(root, rel)
    want = "755" if os.access(staged, os.X_OK) else "644"
    r = {"rel": rel, "live": "/" + rel, "staged": staged, "status": "", "mode": "",
         "owner": "", "wantMode": want, "modeOk": True}
    parent = os.path.dirname(live)
    if os.path.exists(parent) and not os.access(parent, os.X_OK):
        r["status"] = "unreadable"
        return r
    try:
        st = os.stat(live)
    except FileNotFoundError:
        r["status"] = "missing"
        return r
    except PermissionError:
        r["status"] = "unreadable"
        return r
    r["mode"] = "%o" % stat.S_IMODE(st.st_mode)
    r["owner"] = _owner(st)
    r["modeOk"] = r["mode"] == want and r["owner"] == "root:root"
    if not os.access(live, os.R_OK):
        r["status"] = "unreadable"
        return r
    try:
        r["status"] = "same" if _same(live, staged) else "differs"
    except PermissionError:
        r["status"] = "unreadable"
    return r


def read_pkgdb(pkgdb, prefix="/etc/"):
    """{path: (pkg, kind, sha256)} for every file, conf file and link xbps
    has installed under `prefix`, from /var/db/xbps/.PKG-files.plist (world
    readable XML plists; plistlib is stdlib). kind = conf | file | link.
    Plists that don't mention the prefix are skipped unparsed: ~1000 of
    them parse in ~3 s, the ~60 with /etc files in a fraction of that."""
    owned = {}
    needle = b"<string>" + prefix.encode()
    for p in glob.glob(os.path.join(pkgdb, ".*-files.plist")):
        pkg = os.path.basename(p)[1:-len("-files.plist")]
        try:
            with open(p, "rb") as f:
                raw = f.read()
            if needle not in raw:
                continue
            d = plistlib.loads(raw)
        except Exception:
            continue
        for key, kind in (("files", "file"), ("conf_files", "conf"), ("links", "link")):
            for e in d.get(key, []):
                fn = e.get("file", "")
                if fn.startswith(prefix):
                    owned[fn] = (pkg, kind, e.get("sha256", ""))
    return owned


def _sha256(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(65536), b""):
            h.update(chunk)
    return h.hexdigest()


def changed_owned(owned, staged_live, root="/"):
    """Package files whose contents no longer match the package: modified,
    missing, or unreadable (only sudo can tell). Staged ones are left out:
    the staged list already covers them."""
    out = []
    for path in sorted(owned):
        pkg, kind, sha = owned[path]
        if kind == "link" or not sha or path in staged_live:
            continue
        live = os.path.join(root, path.lstrip("/"))
        try:
            if _sha256(live) == sha:
                continue
            status = "modified"
        except FileNotFoundError:
            status = "missing"
        except (PermissionError, IsADirectoryError):
            status = "unreadable"
        except OSError:
            continue
        out.append({"path": path, "pkg": pkg, "kind": kind, "status": status,
                    "machine": path in MACHINE_STATE,
                    "exec": status == "modified" and os.access(live, os.X_OK)})
    return out


def unowned(owned, staged_live, root="/", top="/etc"):
    """Regular files under /etc that no package owns and that aren't staged,
    minus generated files and backups. Symlinks are skipped (localtime,
    fontconfig's conf.d, runit's links are all made by tools). Returns
    (entries, folders that couldn't be listed)."""
    out, blocked = [], []
    base = os.path.join(root, top.lstrip("/"))

    def onerror(e):
        blocked.append("/" + os.path.relpath(e.filename, root))

    for dp, dns, fns in os.walk(base, onerror=onerror):
        dns.sort()
        for fn in sorted(fns):
            full = os.path.join(dp, fn)
            path = "/" + os.path.relpath(full, root)
            if os.path.islink(full) or path in owned or path in staged_live:
                continue
            if path in GENERATED or path.startswith(GENERATED_PREFIXES):
                continue
            if NEWDEFAULT_RE.search(path):
                out.append({"path": path, "kind": "newdefault", "machine": False,
                            "of": NEWDEFAULT_RE.sub("", path), "exec": False})
                continue
            if BACKUP_RE.search(path):
                continue
            out.append({"path": path, "kind": "added", "machine": path in MACHINE_STATE,
                        "of": "", "exec": os.access(full, os.X_OK)})
    return sorted(out, key=lambda e: e["path"]), sorted(blocked)


def files(system, root, pkgdb):
    rels = staged_files(system)
    staged = [compare(system, rel, root) for rel in rels]
    staged_live = {"/" + rel for rel in rels}
    owned = read_pkgdb(pkgdb)
    # Without xbps's file lists every /etc file would look hand-made: say
    # nothing rather than list hundreds (the QML explains pkgdbOk false).
    added, blocked = unowned(owned, staged_live, root) if owned else ([], [])
    return {"system": system, "staged": staged,
            "changed": changed_owned(owned, staged_live, root),
            "added": added, "blocked": blocked,
            "pkgdbOk": bool(owned)}


# ---------------------------------------------------------------- main

def main(argv):
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("mode", choices=("packages", "files"))
    ap.add_argument("--system", default=DEFAULT_SYSTEM)
    ap.add_argument("--root", default="/")
    ap.add_argument("--pkgdb", default="/var/db/xbps")
    a = ap.parse_args(argv)
    t = time.time()
    if a.mode == "packages":
        data = packages(a.system, a.pkgdb)
    else:
        data = files(a.system, a.root, a.pkgdb)
    data["seconds"] = round(time.time() - t, 2)
    data["generated"] = int(time.time())
    json.dump(data, sys.stdout)
    sys.stdout.write("\n")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
