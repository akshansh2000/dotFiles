#!/usr/bin/env python3
"""Tests for packages-state.py (Control centre, Packages & system files).

Run: cd ~/.config/quickshell/control/scripts && python3 -I -B test_packages_state.py
Everything runs on a fake root and pkgdb in a temp folder; the one test that
calls xbps is skipped when xbps-query isn't installed.
"""
import hashlib, importlib.util, os, plistlib, shutil, stat, sys, tempfile, unittest

HERE = os.path.dirname(os.path.abspath(__file__))
spec = importlib.util.spec_from_file_location("packages_state", os.path.join(HERE, "packages-state.py"))
ps = importlib.util.module_from_spec(spec)
spec.loader.exec_module(ps)


class Parsing(unittest.TestCase):
    def test_pkgname(self):
        self.assertEqual(ps.pkgname("font-hack-ttf-3.003_2"), "font-hack-ttf")
        self.assertEqual(ps.pkgname("ImageMagick-7.1.2.35_2"), "ImageMagick")
        self.assertEqual(ps.pkgname("python3-pip-25.0_1"), "python3-pip")
        self.assertEqual(ps.pkgname("ca-certificates-20250419+3.134_1"), "ca-certificates")
        self.assertEqual(ps.pkgname("7zip-26.06_1"), "7zip")
        self.assertEqual(ps.pkgname("noversion"), "noversion")

    def test_read_list_ignores_blanks_and_comments(self):
        self.assertEqual(ps.read_list("a\n\n# note\nb  # why\n  c\n"), ["a", "b", "c"])

    def test_drift_both_ways_sorted_case_insensitively(self):
        extra, missing = ps.drift(["mpv", "Waybar", "zip"], ["mpv", "vlc", "7zip", "Go", "zip"])
        self.assertEqual(extra, ["7zip", "Go", "vlc"])
        self.assertEqual(missing, ["Waybar"])
        self.assertEqual(ps.drift(["a"], ["a"]), ([], []))

    def test_parse_updates(self):
        text = ("bat-0.27.0_1 update x86_64 https://repo/current 7384239 3436252\n"
                "libyuv-0.0.1922.20251020_1 install x86_64 https://repo/current 1165018 244490\n"
                "WARNING: something odd\n\n")
        items = ps.parse_updates(text)
        self.assertEqual([i["name"] for i in items], ["bat", "libyuv"])
        self.assertEqual(items[0]["version"], "0.27.0_1")
        self.assertEqual(items[1]["action"], "install")
        self.assertEqual(items[0]["download"], 3436252)
        self.assertEqual(ps.parse_updates(""), [])


class Tree(unittest.TestCase):
    """A fake system/ dir, a fake / and a fake /var/db/xbps."""

    def setUp(self):
        self.tmp = tempfile.mkdtemp()
        self.system = os.path.join(self.tmp, "system")
        self.root = os.path.join(self.tmp, "root")
        self.pkgdb = os.path.join(self.tmp, "pkgdb")
        for d in (self.system, self.root, self.pkgdb):
            os.makedirs(d)
        # top-level files of system/ are scripts and lists, not staged files
        self.write(self.system, "install.sh", "#!/bin/sh\n", 0o755)
        self.write(self.system, "packages.txt", "mpv\n")

    def tearDown(self):
        for dp, dns, _ in os.walk(self.tmp):
            for d in dns:
                os.chmod(os.path.join(dp, d), 0o755)
        shutil.rmtree(self.tmp)

    def write(self, base, rel, text, mode=0o644):
        p = os.path.join(base, rel)
        os.makedirs(os.path.dirname(p), exist_ok=True)
        with open(p, "w") as f:
            f.write(text)
        os.chmod(p, mode)
        return p

    def plist(self, pkg, files=(), conf=(), links=()):
        def ent(path, text):
            return {"file": path, "sha256": hashlib.sha256(text.encode()).hexdigest()}
        d = {"files": [ent(p, t) for p, t in files],
             "conf_files": [ent(p, t) for p, t in conf],
             "links": [{"file": p, "target": "/x"} for p in links]}
        with open(os.path.join(self.pkgdb, f".{pkg}-files.plist"), "wb") as f:
            plistlib.dump(d, f)

    # ---- staged files

    def test_staged_files_skip_top_level(self):
        self.write(self.system, "etc/iwd/main.conf", "x")
        self.write(self.system, "usr/local/libexec/helper", "x", 0o755)
        self.assertEqual(ps.staged_files(self.system),
                         ["etc/iwd/main.conf", "usr/local/libexec/helper"])

    def test_compare_same_differs_missing(self):
        self.write(self.system, "etc/a.conf", "one\n")
        self.write(self.system, "etc/b.conf", "two\n")
        self.write(self.system, "etc/c.conf", "three\n")
        self.write(self.root, "etc/a.conf", "one\n")
        self.write(self.root, "etc/b.conf", "TWO\n")
        st = {r: ps.compare(self.system, r, self.root)["status"] for r in ("etc/a.conf", "etc/b.conf", "etc/c.conf")}
        self.assertEqual(st, {"etc/a.conf": "same", "etc/b.conf": "differs", "etc/c.conf": "missing"})

    def test_compare_wanted_mode_follows_exec_bit(self):
        self.write(self.system, "etc/rc.local", "x", 0o775)   # group-writable staged copy
        self.write(self.root, "etc/rc.local", "x", 0o755)
        self.write(self.system, "etc/x.rules", "x", 0o664)
        self.write(self.root, "etc/x.rules", "x", 0o664)
        a = ps.compare(self.system, "etc/rc.local", self.root)
        b = ps.compare(self.system, "etc/x.rules", self.root)
        self.assertEqual((a["wantMode"], a["mode"]), ("755", "755"))
        self.assertEqual((b["wantMode"], b["mode"]), ("644", "664"))
        self.assertFalse(b["modeOk"])          # 664 is the 2026-10-10 bug
        self.assertEqual(b["status"], "same")  # contents still match

    @unittest.skipIf(os.geteuid() == 0, "root reads everything")
    def test_compare_unreadable_file_and_folder(self):
        self.write(self.system, "etc/secret.conf", "x")
        self.write(self.root, "etc/secret.conf", "x", 0o600)
        os.chmod(os.path.join(self.root, "etc/secret.conf"), 0o000)
        self.write(self.system, "etc/polkit-1/rules.d/50-x.rules", "x")
        self.write(self.root, "etc/polkit-1/rules.d/50-x.rules", "x")
        os.chmod(os.path.join(self.root, "etc/polkit-1/rules.d"), 0o600)
        self.assertEqual(ps.compare(self.system, "etc/secret.conf", self.root)["status"], "unreadable")
        r = ps.compare(self.system, "etc/polkit-1/rules.d/50-x.rules", self.root)
        self.assertEqual(r["status"], "unreadable")
        self.assertEqual(r["mode"], "")

    # ---- the reverse question

    def test_read_pkgdb_only_prefix(self):
        self.plist("chrony", files=[("/etc/sv/chronyd/run", "run"), ("/usr/bin/chronyd", "bin")],
                   conf=[("/etc/chrony.conf", "conf")], links=["/etc/sv/chronyd/supervise"])
        self.plist("zip", files=[("/usr/bin/zip", "zip")])
        owned = ps.read_pkgdb(self.pkgdb)
        self.assertEqual(sorted(owned), ["/etc/chrony.conf", "/etc/sv/chronyd/run", "/etc/sv/chronyd/supervise"])
        self.assertEqual(owned["/etc/chrony.conf"][:2], ("chrony", "conf"))
        self.assertEqual(owned["/etc/sv/chronyd/supervise"][1], "link")

    def test_read_pkgdb_survives_a_broken_plist(self):
        with open(os.path.join(self.pkgdb, ".bad-files.plist"), "wb") as f:
            f.write(b"<string>/etc/ not a plist")
        self.assertEqual(ps.read_pkgdb(self.pkgdb), {})

    def test_changed_owned(self):
        self.plist("chrony", files=[("/etc/sv/chronyd/run", "run")], conf=[("/etc/chrony.conf", "conf")])
        self.plist("base-files", conf=[("/etc/passwd", "root"), ("/etc/gone.conf", "x")])
        self.plist("seatd", files=[("/etc/sv/seatd/run", "orig")])
        self.write(self.root, "etc/sv/chronyd/run", "run", 0o755)       # untouched
        self.write(self.root, "etc/chrony.conf", "edited")               # modified conf
        self.write(self.root, "etc/passwd", "root\nme")                  # machine state
        self.write(self.root, "etc/sv/seatd/run", "edited", 0o755)       # modified non-conf
        owned = ps.read_pkgdb(self.pkgdb)
        got = {c["path"]: c for c in ps.changed_owned(owned, set(), self.root)}
        self.assertEqual(sorted(got), ["/etc/chrony.conf", "/etc/gone.conf", "/etc/passwd", "/etc/sv/seatd/run"])
        self.assertEqual(got["/etc/gone.conf"]["status"], "missing")
        self.assertTrue(got["/etc/passwd"]["machine"])
        self.assertEqual(got["/etc/sv/seatd/run"]["kind"], "file")
        self.assertTrue(got["/etc/sv/seatd/run"]["exec"])
        # a staged file is the staged list's business, not this one's
        self.assertNotIn("/etc/chrony.conf",
                         [c["path"] for c in ps.changed_owned(owned, {"/etc/chrony.conf"}, self.root)])

    def test_unowned(self):
        self.plist("chrony", conf=[("/etc/chrony.conf", "conf")])
        self.write(self.root, "etc/chrony.conf", "conf")
        self.write(self.root, "etc/sv/tailscaled/conf", "set -- --x")     # hand-made
        self.write(self.root, "etc/iwd/main.conf", "x")                    # staged
        self.write(self.root, "etc/shadow", "x")                           # machine state
        self.write(self.root, "etc/shadow-", "x")                          # backup
        self.write(self.root, "etc/passwd.OLD", "x")                       # backup
        self.write(self.root, "etc/ld.so.cache", "x")                      # generated
        self.write(self.root, "etc/ssl/certs/abc.0", "x")                  # generated
        self.write(self.root, "etc/ssh/ssh_host_rsa_key", "x")             # generated
        self.write(self.root, "etc/dhcpcd.conf.new-10.5.2_1", "x")         # xbps's new default
        os.symlink("/usr/share/zoneinfo/UTC", os.path.join(self.root, "etc/localtime"))
        owned = ps.read_pkgdb(self.pkgdb)
        got, blocked = ps.unowned(owned, {"/etc/iwd/main.conf"}, self.root)
        self.assertEqual([e["path"] for e in got],
                         ["/etc/dhcpcd.conf.new-10.5.2_1", "/etc/shadow", "/etc/sv/tailscaled/conf"])
        self.assertEqual(got[0]["kind"], "newdefault")
        self.assertEqual(got[0]["of"], "/etc/dhcpcd.conf")
        self.assertTrue(got[1]["machine"])
        self.assertFalse(got[2]["machine"])
        self.assertEqual(blocked, [])

    @unittest.skipIf(os.geteuid() == 0, "root reads everything")
    def test_unowned_reports_unlistable_folders(self):
        self.write(self.root, "etc/polkit-1/rules.d/50-x.rules", "x")
        os.chmod(os.path.join(self.root, "etc/polkit-1/rules.d"), 0o000)
        _, blocked = ps.unowned({}, set(), self.root)
        self.assertEqual(blocked, ["/etc/polkit-1/rules.d"])

    def test_files_end_to_end(self):
        self.write(self.system, "etc/iwd/main.conf", "a")
        self.write(self.root, "etc/iwd/main.conf", "b")
        d = ps.files(self.system, self.root, self.pkgdb)
        self.assertEqual([(s["rel"], s["status"]) for s in d["staged"]], [("etc/iwd/main.conf", "differs")])
        self.assertEqual(d["changed"], [])
        self.assertFalse(d["pkgdbOk"])

    def test_packages_without_list(self):
        os.remove(os.path.join(self.system, "packages.txt"))
        d = ps.packages(self.system, self.pkgdb)
        self.assertTrue(any("packages.txt" in e for e in d["errors"]))
        self.assertEqual(d["listedCount"], -1)
        self.assertNotIn("services", d)

    @unittest.skipUnless(shutil.which("xbps-query"), "needs xbps")
    def test_packages_counts(self):
        d = ps.packages(self.system, self.pkgdb)
        self.assertEqual(d["listedCount"], 1)
        self.assertGreater(d["installedCount"], 0)


if __name__ == "__main__":
    unittest.main(verbosity=2)
