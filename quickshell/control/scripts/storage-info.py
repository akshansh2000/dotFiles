#!/usr/bin/env python3
"""Storage facts for the Control centre's Storage section (2026-12-03), as JSON.

Read-only and no root: lsblk, findmnt, /proc/swaps, `btrfs filesystem usage
-b` (works as a user, minus the per-device chunk table) and sysfs (NVMe model,
firmware, link and temperature; btrfs's per-device error counters, which
`btrfs device stats` would want root for). Every source is optional: a missing
tool or a refused read becomes a line in "notes", never a crash or an empty
panel. Tests: python3 -I test_storage_info.py (in this folder).

  usage: python3 -I storage-info.py
"""
import glob, json, os, re, shutil, subprocess, sys

# Filesystems that live on a block device (or the user cares about): the rest
# of findmnt's list is proc/sys/cgroup/run noise.
TMP = "/tmp"
SECTOR = 512          # lsblk START is in 512-byte sectors, whatever the disk
GAP_MIN = 1 << 30     # unpartitioned space worth drawing: 1 GiB and up


def run(cmd):
    """(stdout, stderr, code); code None when the tool isn't installed."""
    if not shutil.which(cmd[0]):
        return "", f"{cmd[0]}: not installed", None
    try:
        p = subprocess.run(cmd, capture_output=True, text=True, timeout=20)
    except (OSError, subprocess.TimeoutExpired) as e:
        return "", str(e), 1
    return p.stdout, p.stderr, p.returncode


def read(path):
    try:
        with open(path) as f:
            return f.read().strip()
    except OSError:
        return None


# ---- partitions (lsblk) ----
LSBLK = ["lsblk", "-J", "-b", "-o",
         "NAME,PATH,TYPE,SIZE,START,FSTYPE,PARTTYPENAME,PARTLABEL,LABEL,"
         "MOUNTPOINTS,FSUSED,FSSIZE,MODEL,TRAN,RM"]


def disks(lsblk, swaps):
    """lsblk -J output -> disks with their partitions in on-disk order, plus
    any unpartitioned gap of 1 GiB or more as {"gap": true}. A swap
    partition's use comes from /proc/swaps (lsblk has no FSUSED for swap)."""
    swap_by_dev = {s["device"]: s for s in swaps}
    out = []
    for d in lsblk.get("blockdevices", []):
        if d.get("type") != "disk":
            continue
        parts = sorted((c for c in d.get("children") or [] if c.get("type") == "part"),
                       key=lambda c: c.get("start") or 0)
        rows, pos = [], 0
        for c in parts:
            start = (c.get("start") or 0) * SECTOR
            if start - pos >= GAP_MIN:
                rows.append({"gap": True, "size": start - pos})
            mounts = [m for m in c.get("mountpoints") or [] if m]
            used, size = c.get("fsused"), c.get("fssize")
            sw = swap_by_dev.get(c.get("path"))
            if sw:
                mounts, used, size = ["[SWAP]"], sw["used"], sw["size"]
            rows.append({
                "gap": False,
                "name": c.get("name") or "",
                "path": c.get("path") or "",
                "size": c.get("size") or 0,
                "fstype": c.get("fstype") or "",
                "parttype": c.get("parttypename") or "",
                "partlabel": c.get("partlabel") or "",
                "label": c.get("label") or "",
                "mounts": mounts,
                "used": used,
                "fssize": size,
            })
            pos = start + (c.get("size") or 0)
        size = d.get("size") or 0
        if size - pos >= GAP_MIN and parts:
            rows.append({"gap": True, "size": size - pos})
        out.append({
            "name": d.get("name") or "",
            "path": d.get("path") or "",
            "size": size,
            "model": (d.get("model") or "").strip(),
            "tran": d.get("tran") or "",
            "removable": bool(d.get("rm")),
            "parts": rows,
        })
    return out


# ---- mounted filesystems (findmnt) ----
FINDMNT = ["findmnt", "-J", "-b", "-l", "-o",
           "TARGET,SOURCE,FSTYPE,UUID,OPTIONS,SIZE,USED,AVAIL"]


def mounts(findmnt):
    """Real filesystems (source /dev/...) plus /tmp, one row each (a device
    mounted twice - btrfs subvolumes - is listed once, at its first target)."""
    out, seen = [], set()
    for f in findmnt.get("filesystems", []):
        src, target = f.get("source") or "", f.get("target") or ""
        if not (src.startswith("/dev/") or target == TMP):
            continue
        dev = re.sub(r"\[.*\]$", "", src)   # btrfs: /dev/x[/subvol]
        if src.startswith("/dev/") and dev in seen:
            continue
        seen.add(dev)
        out.append({
            "target": target,
            "source": dev,
            "fstype": f.get("fstype") or "",
            "uuid": f.get("uuid") or "",
            "options": f.get("options") or "",
            "size": f.get("size") or 0,
            "used": f.get("used") or 0,
            "avail": f.get("avail") or 0,
        })
    return out


def parse_swaps(text):
    """/proc/swaps (sizes in KiB) -> [{device, type, size, used}] in bytes."""
    out = []
    for line in text.splitlines()[1:]:
        f = line.split()
        if len(f) >= 4 and f[2].isdigit() and f[3].isdigit():
            out.append({"device": f[0], "type": f[1],
                        "size": int(f[2]) * 1024, "used": int(f[3]) * 1024})
    return out


# ---- btrfs ----
def parse_btrfs_usage(text):
    """`btrfs filesystem usage -b` -> numbers. As a user the "Overall" block
    and the per-profile lines are there; "Device slack" is garbage without
    root (an unsigned wrap), so it's skipped."""
    keys = {"Device size": "device", "Device allocated": "allocated",
            "Device unallocated": "unallocated", "Used": "used",
            "Free (estimated)": "free", "Global reserve": "reserve",
            "Data ratio": "dataRatio", "Metadata ratio": "metadataRatio"}
    out, profiles = {}, []
    for line in text.splitlines():
        m = re.match(r"^\s+([A-Za-z ()]+):\s+([0-9.]+)", line)
        if m and m.group(1).strip() in keys:
            v = m.group(2)
            out[keys[m.group(1).strip()]] = float(v) if "." in v else int(v)
            continue
        m = re.match(r"^(Data|Metadata|System),(\w+): Size:(\d+), Used:(\d+)", line)
        if m:
            profiles.append({"type": m.group(1), "profile": m.group(2),
                             "size": int(m.group(3)), "used": int(m.group(4))})
    out["profiles"] = profiles
    return out


def mount_options(opts):
    """The btrfs mount options that matter for the doc's decisions."""
    o = dict((k, v) for k, _, v in (x.partition("=") for x in opts.split(",")))
    comp = o.get("compress-force") or o.get("compress") or ""
    return {
        "subvol": o.get("subvol", ""),
        "subvolid": o.get("subvolid", ""),
        "topLevel": o.get("subvolid") == "5",
        "compress": comp,
        # a bare `discard` is the synchronous kind
        "discard": (o["discard"] or "sync") if "discard" in o else "",
        "ssd": "ssd" in o,
        "spaceCache": o.get("space_cache", ""),
    }


def error_stats(uuid, sysfs="/sys/fs/btrfs"):
    """Sum of every device's error counters (kernel >= 5.14 has them in sysfs,
    readable by anyone); None if there's nothing to read."""
    total, found = {}, False
    for path in glob.glob(os.path.join(sysfs, uuid, "devinfo", "*", "error_stats")):
        text = read(path)
        if text is None:
            continue
        found = True
        for line in text.splitlines():
            k, _, v = line.partition(" ")
            if v.strip().isdigit():
                total[k] = total.get(k, 0) + int(v)
    return total if found else None


def btrfs(mnts, notes):
    out = []
    for m in (m for m in mnts if m["fstype"] == "btrfs"):
        entry = {"target": m["target"], "source": m["source"], "uuid": m["uuid"],
                 "options": mount_options(m["options"]),
                 "errors": error_stats(m["uuid"]) if m["uuid"] else None,
                 "command": f"btrfs filesystem usage -b {m['target']}"}
        stdout, stderr, code = run(["btrfs", "filesystem", "usage", "-b", m["target"]])
        if code is None:
            notes.append("btrfs-progs isn't installed, so there's no allocation view: xbps-install btrfs-progs")
        elif code != 0:
            notes.append(f"btrfs filesystem usage {m['target']} failed: {stderr.strip()[:200]}")
        else:
            entry["usage"] = parse_btrfs_usage(stdout)
            entry["rootOnly"] = "run as root" in stderr
        out.append(entry)
    return out


# ---- NVMe (sysfs) ----
PCIE_GEN = {"2.5": "1.0", "5.0": "2.0", "8.0": "3.0", "16.0": "4.0", "32.0": "5.0", "64.0": "6.0"}


def pcie_link(max_speed, width, cur_speed=""):
    """sysfs "8.0 GT/s PCIe" + "4" -> "PCIe 3.0 x4". The link drops to a
    slower speed to save power when idle, so the current one is added when it
    differs: "PCIe 3.0 x4, now 5.0 GT/s"."""
    rate = lambda s: (re.match(r"([\d.]+) GT/s", s) or [None, None])[1]
    top, now = rate(max_speed), rate(cur_speed)
    if not top:
        return cur_speed or max_speed
    gen = PCIE_GEN.get(top)
    out = (f"PCIe {gen}" if gen else f"PCIe {top} GT/s") + (f" x{width}" if width else "")
    return out + (f", now {now} GT/s" if now and now != top else "")


def nvme(sysfs="/sys/class/nvme"):
    out = []
    for ctrl in sorted(glob.glob(os.path.join(sysfs, "nvme*"))):
        temps = []
        for h in sorted(glob.glob(os.path.join(ctrl, "hwmon*"))) + \
                sorted(glob.glob(os.path.join(ctrl, "device", "hwmon", "hwmon*"))):
            for t in sorted(glob.glob(os.path.join(h, "temp*_input"))):
                base = t[:-len("_input")]
                val = read(t)
                if val is None or not val.lstrip("-").isdigit():
                    continue
                mx = read(base + "_max")
                crit = read(base + "_crit")
                temps.append({
                    "label": read(base + "_label") or os.path.basename(base),
                    "c": int(val) / 1000,
                    # unset limits read as huge (65261.85 °C) or absent
                    "max": int(mx) / 1000 if mx and mx.isdigit() and int(mx) < 200000 else None,
                    "crit": int(crit) / 1000 if crit and crit.isdigit() and int(crit) < 200000 else None,
                })
        dev = os.path.join(ctrl, "device")
        link = pcie_link(read(os.path.join(dev, "max_link_speed")) or "",
                         read(os.path.join(dev, "max_link_width")) or "",
                         read(os.path.join(dev, "current_link_speed")) or "")
        out.append({
            "name": os.path.basename(ctrl),
            "model": read(os.path.join(ctrl, "model")) or "",
            "firmware": read(os.path.join(ctrl, "firmware_rev")) or "",
            "transport": read(os.path.join(ctrl, "transport")) or "",
            "state": read(os.path.join(ctrl, "state")) or "",
            "link": link,
            "temps": temps,
        })
    return out


def main():
    notes = []
    swap_text = read("/proc/swaps")
    swaps = parse_swaps(swap_text) if swap_text is not None else []

    stdout, stderr, code = run(LSBLK)
    try:
        dks = disks(json.loads(stdout), swaps) if code == 0 else []
    except ValueError:
        dks = []
    if not dks:
        notes.append("lsblk gave no disks: " + (stderr.strip()[:200] or "no output"))

    stdout, stderr, code = run(FINDMNT)
    try:
        mnts = mounts(json.loads(stdout)) if code == 0 else []
    except ValueError:
        mnts = []
    if not mnts:
        notes.append("findmnt gave no filesystems: " + (stderr.strip()[:200] or "no output"))

    json.dump({
        "disks": dks,
        "mounts": mnts,
        "swaps": swaps,
        "btrfs": btrfs(mnts, notes),
        "nvme": nvme(),
        "smartctl": bool(shutil.which("smartctl")),
        "notes": notes,
    }, sys.stdout)
    print()


if __name__ == "__main__":
    main()
