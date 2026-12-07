#!/usr/bin/env python3
"""Tests for storage-info.py (the Storage section's facts) and storage-du.py
(its biggest-folders scan). Fixtures are trimmed copies of this laptop's
real output (2026-12-03).

Run: python3 -I ~/.config/quickshell/control/scripts/test_storage_info.py -v
"""
import importlib.util, json, os, shutil, sys, tempfile, unittest

HERE = os.path.dirname(os.path.abspath(__file__))
sys.dont_write_bytecode = True   # no __pycache__ next to the scripts


def load(name):
    spec = importlib.util.spec_from_file_location(name.replace("-", "_"), os.path.join(HERE, name + ".py"))
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


si = load("storage-info")
sdu = load("storage-du")

GiB = 1 << 30

LSBLK = {"blockdevices": [
    {"name": "nvme0n1", "path": "/dev/nvme0n1", "type": "disk", "size": 1024209543168,
     "model": "SAMSUNG MZVLQ1T0HBLB-00B00              ", "tran": "nvme", "rm": False, "children": [
        # deliberately out of order: the bar must follow START, not lsblk's order
        {"name": "nvme0n1p6", "path": "/dev/nvme0n1p6", "type": "part", "size": 34359738368,
         "start": 1931259904, "fstype": "swap", "mountpoints": ["[SWAP]"]},
        {"name": "nvme0n1p1", "path": "/dev/nvme0n1p1", "type": "part", "size": 272629760,
         "start": 2048, "fstype": "vfat", "label": "SYSTEM", "parttypename": "EFI System",
         "mountpoints": ["/boot/efi"], "fsused": 51838976, "fssize": 268435456},
        {"name": "nvme0n1p4", "path": "/dev/nvme0n1p4", "type": "part", "size": 536869863424,
         "start": 530362368, "fstype": "ntfs", "label": "Data", "mountpoints": [None]},
    ]},
    {"name": "zram0", "type": "disk", "size": 100, "children": None},
    {"name": "loop0", "type": "loop", "size": 100},
]}

SWAPS = """Filename				Type		Size		Used		Priority
/dev/nvme0n1p6                          partition	33554428	1360948		-2
"""

USAGE = """Overall:
    Device size:		      180388626432
    Device allocated:		      120284250112
    Device unallocated:		       60104376320
    Device missing:		                 0
    Device slack:		18446743893673246720
    Used:			       83693264896
    Free (estimated):		       91291099136	(min: 61238910976)
    Free (statfs, df):		       91290050560
    Data ratio:			              1.00
    Metadata ratio:		              2.00
    Global reserve:		         203423744	(used: 0)
    Multiple profiles:		                no

Data,single: Size:111677538304, Used:80490815488 (72.07%)

Metadata,DUP: Size:4294967296, Used:1601208320 (37.28%)

System,DUP: Size:8388608, Used:16384 (0.20%)
"""

FINDMNT = {"filesystems": [
    {"target": "/proc", "source": "proc", "fstype": "proc"},
    {"target": "/", "source": "/dev/nvme0n1p5", "fstype": "btrfs", "uuid": "u1",
     "options": "rw,relatime,ssd,discard=async,space_cache=v2,subvolid=5,subvol=/",
     "size": 10, "used": 4, "avail": 6},
    {"target": "/home", "source": "/dev/nvme0n1p5[/@home]", "fstype": "btrfs", "uuid": "u1",
     "options": "rw,subvolid=257,subvol=/@home", "size": 10, "used": 4, "avail": 6},
    {"target": "/run", "source": "tmpfs", "fstype": "tmpfs"},
    {"target": "/tmp", "source": "tmpfs", "fstype": "tmpfs", "size": 8, "used": 1, "avail": 7},
]}


class Partitions(unittest.TestCase):
    def setUp(self):
        self.d = si.disks(LSBLK, si.parse_swaps(SWAPS))

    def test_only_real_disks(self):
        # zram0 is a "disk" too, but has no partitions: it stays, loops go
        self.assertEqual([d["name"] for d in self.d], ["nvme0n1", "zram0"])

    def test_on_disk_order_and_gaps(self):
        parts = self.d[0]["parts"]
        names = [p.get("name", "gap") for p in parts]
        # p1 ends at 266 MiB, p4 starts at ~253 GiB: a gap; p6 after another; the
        # last ~0.97 GiB after p6 is under the 1 GiB threshold, so no tail gap
        self.assertEqual(names, ["nvme0n1p1", "gap", "nvme0n1p4", "gap", "nvme0n1p6"])
        self.assertTrue(all(p["size"] >= GiB for p in parts if p["gap"]))

    def test_model_trimmed_and_fields(self):
        self.assertEqual(self.d[0]["model"], "SAMSUNG MZVLQ1T0HBLB-00B00")
        p1 = self.d[0]["parts"][0]
        self.assertEqual((p1["label"], p1["mounts"], p1["used"]), ("SYSTEM", ["/boot/efi"], 51838976))

    def test_swap_use_from_proc_swaps(self):
        sw = [p for p in self.d[0]["parts"] if p.get("fstype") == "swap"][0]
        self.assertEqual(sw["used"], 1360948 * 1024)
        self.assertEqual(sw["fssize"], 33554428 * 1024)

    def test_null_mountpoint_dropped(self):
        p4 = [p for p in self.d[0]["parts"] if p.get("name") == "nvme0n1p4"][0]
        self.assertEqual(p4["mounts"], [])
        self.assertIsNone(p4["used"])


class Mounts(unittest.TestCase):
    def test_filter_and_dedupe(self):
        m = si.mounts(FINDMNT)
        self.assertEqual([x["target"] for x in m], ["/", "/tmp"])

    def test_swaps_bad_lines(self):
        self.assertEqual(si.parse_swaps("header\ngarbage line\n"), [])


class Btrfs(unittest.TestCase):
    def test_usage(self):
        u = si.parse_btrfs_usage(USAGE)
        self.assertEqual(u["device"], 180388626432)
        self.assertEqual(u["unallocated"], 60104376320)
        self.assertEqual(u["free"], 91291099136)
        self.assertEqual(u["metadataRatio"], 2.0)
        self.assertNotIn("slack", json.dumps(u))
        self.assertEqual([p["type"] for p in u["profiles"]], ["Data", "Metadata", "System"])
        self.assertEqual(u["profiles"][1], {"type": "Metadata", "profile": "DUP",
                                            "size": 4294967296, "used": 1601208320})

    def test_usage_garbage(self):
        self.assertEqual(si.parse_btrfs_usage("ERROR: nope\n"), {"profiles": []})

    def test_options(self):
        o = si.mount_options("rw,relatime,ssd,discard=async,space_cache=v2,subvolid=5,subvol=/")
        self.assertTrue(o["topLevel"])
        self.assertEqual((o["compress"], o["discard"], o["spaceCache"]), ("", "async", "v2"))
        o = si.mount_options("rw,compress=zstd:3,discard,subvolid=256,subvol=/@")
        self.assertFalse(o["topLevel"])
        self.assertEqual((o["compress"], o["discard"], o["ssd"]), ("zstd:3", "sync", False))

    def test_error_stats(self):
        tmp = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, tmp)
        for dev, n in (("1", 0), ("2", 3)):
            os.makedirs(os.path.join(tmp, "u1", "devinfo", dev))
            with open(os.path.join(tmp, "u1", "devinfo", dev, "error_stats"), "w") as f:
                f.write(f"write_errs {n}\nread_errs 1\n")
        self.assertEqual(si.error_stats("u1", tmp), {"write_errs": 3, "read_errs": 2})
        self.assertIsNone(si.error_stats("missing", tmp))


class Nvme(unittest.TestCase):
    def test_sysfs(self):
        tmp = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, tmp)
        c = os.path.join(tmp, "nvme0")
        h = os.path.join(c, "hwmon0")
        os.makedirs(h)
        os.makedirs(os.path.join(c, "device"))
        files = {
            "model": "SAMSUNG X   \n", "firmware_rev": "FXM7201Q\n", "transport": "pcie\n",
            "device/max_link_speed": "8.0 GT/s PCIe\n", "device/max_link_width": "4\n",
            "device/current_link_speed": "5.0 GT/s PCIe\n",
            "hwmon0/temp1_input": "35850\n", "hwmon0/temp1_label": "Composite\n",
            "hwmon0/temp1_max": "82850\n", "hwmon0/temp1_crit": "84850\n",
            "hwmon0/temp2_input": "36850\n", "hwmon0/temp2_max": "65261850\n",
        }
        for rel, text in files.items():
            with open(os.path.join(c, rel), "w") as f:
                f.write(text)
        n = si.nvme(tmp)[0]
        self.assertEqual((n["model"], n["firmware"], n["link"]), ("SAMSUNG X", "FXM7201Q", "PCIe 3.0 x4, now 5.0 GT/s"))
        self.assertEqual(n["temps"][0], {"label": "Composite", "c": 35.85, "max": 82.85, "crit": 84.85})
        # an unset limit (65261.85 °C) is no limit; no label -> the file's name
        self.assertEqual(n["temps"][1], {"label": "temp2", "c": 36.85, "max": None, "crit": None})

    def test_link(self):
        self.assertEqual(si.pcie_link("16.0 GT/s PCIe", "", "16.0 GT/s PCIe"), "PCIe 4.0")
        self.assertEqual(si.pcie_link("Unknown", "4", ""), "Unknown")
        self.assertEqual(si.pcie_link("", "", "8.0 GT/s PCIe"), "8.0 GT/s PCIe")

    def test_no_nvme(self):
        self.assertEqual(si.nvme("/nonexistent"), [])


class Du(unittest.TestCase):
    OUT = ("5662244864\t/home/u/.cache\n"
           "25282957312\t/home/u/Code\n"
           "12359364608\t/home/u/.local\n"
           "du: cannot read directory '/home/u/x': Permission denied\n"
           "64369672192\t/home/u\n")

    def test_parse(self):
        total, e = sdu.parse_du(self.OUT, "/home/u/")
        self.assertEqual(total, 64369672192)
        self.assertEqual([x["path"] for x in e], ["/home/u/Code", "/home/u/.local", "/home/u/.cache"])

    def test_scan_and_cache(self):
        tmp = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, tmp)
        home = os.path.join(tmp, "home")
        os.makedirs(os.path.join(home, "big"))
        os.makedirs(os.path.join(home, "small"))
        with open(os.path.join(home, "big", "f"), "wb") as f:
            f.write(os.urandom(200_000))
        with open(os.path.join(home, "loose"), "wb") as f:
            f.write(os.urandom(50_000))
        data = sdu.scan(home)
        self.assertEqual([os.path.basename(e["path"]) for e in data["entries"]], ["big", "small"])
        self.assertGreater(data["files"], 0)   # "loose" sits directly in home
        cache = os.path.join(tmp, "c", "storage-du.json")
        sdu.write_cache(data, cache)
        with open(cache) as f:
            self.assertEqual(json.load(f), data)


if __name__ == "__main__":
    unittest.main()
