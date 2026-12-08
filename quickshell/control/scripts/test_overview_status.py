#!/usr/bin/env python3
"""Tests for overview-status.py, the Control centre Overview's helper.

Run: cd ~/.config/quickshell/control/scripts && python3 -I -B test_overview_status.py -v
(-B: no __pycache__ in the repo). The runit test starts a throwaway runsv on
a dummy service in a temp dir - never a real one - and skips without runsv.
"""
import importlib.util, io, json, os, shutil, subprocess, sys, tempfile, time, unittest
from contextlib import redirect_stdout

HERE = os.path.dirname(os.path.abspath(__file__))
spec = importlib.util.spec_from_file_location("overview_status", os.path.join(HERE, "overview-status.py"))
ov = importlib.util.module_from_spec(spec)
spec.loader.exec_module(ov)


class Formatting(unittest.TestCase):
    def test_human_seconds(self):
        self.assertEqual(ov.human_seconds(0), "0 s")
        self.assertEqual(ov.human_seconds(59), "59 s")
        self.assertEqual(ov.human_seconds(60), "1 min")
        self.assertEqual(ov.human_seconds(3600), "1 h")
        self.assertEqual(ov.human_seconds(3660), "1 h 1 min")
        self.assertEqual(ov.human_seconds(86400), "1 d")
        self.assertEqual(ov.human_seconds(349770), "4 d 1 h")
        self.assertEqual(ov.human_seconds(-5), "0 s")

    def test_gib_pair(self):
        G = 2**30
        self.assertEqual(ov.gib_pair(6.5 * G, 15 * G), "6.5 / 15.0 GiB")
        self.assertEqual(ov.gib_pair(83 * G, 168 * G), "83 / 168 GiB")

    def test_tilde(self):
        self.assertEqual(ov.tilde(ov.HOME + "/.local/sv/x"), "~/.local/sv/x")
        self.assertEqual(ov.tilde(ov.HOME), "~")
        self.assertEqual(ov.tilde(ov.HOME + "x/y"), ov.HOME + "x/y")   # a sibling, not inside
        self.assertEqual(ov.tilde("/etc"), "/etc")


class SvStatusLines(unittest.TestCase):
    def test_run(self):
        self.assertEqual(ov.classify_sv("run: ~/.local/sv/quickshell: (pid 1567) 349770s"), (True, "up 4 d 1 h"))

    def test_run_with_log(self):
        ok, detail = ov.classify_sv("run: x: (pid 12) 5s; run: log: (pid 13) 5s")
        self.assertTrue(ok)
        self.assertEqual(detail, "up 5 s")

    def test_down_fail_finish_warning(self):
        for line in ("down: ~/.local/sv/x: 3s, normally up",
                     "fail: ~/.local/sv/x: unable to change to service directory: file does not exist",
                     "finish: ~/.local/sv/x: (pid 9) 0s",
                     "warning: ~/.local/sv/x: unable to open supervise/ok: file does not exist"):
            ok, detail = ov.classify_sv(line)
            self.assertFalse(ok, line)
            self.assertEqual(detail, line)

    def test_empty(self):
        self.assertEqual(ov.classify_sv(""), (False, "sv printed nothing"))


class BranchLine(unittest.TestCase):
    def test_tracking(self):
        self.assertEqual(ov.parse_branch("## river-void-2026...origin/river-void-2026"),
                         ("river-void-2026", "origin/river-void-2026", 0, 0))

    def test_ahead_behind(self):
        self.assertEqual(ov.parse_branch("## main...origin/main [ahead 2, behind 1]"), ("main", "origin/main", 2, 1))
        self.assertEqual(ov.parse_branch("## main...origin/main [behind 3]"), ("main", "origin/main", 0, 3))

    def test_no_upstream_and_new_repo(self):
        self.assertEqual(ov.parse_branch("## topic"), ("topic", "", 0, 0))
        self.assertEqual(ov.parse_branch("## No commits yet on main"), ("main", "", 0, 0))


class Checks(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.mkdtemp()
        self.root = os.path.join(self.tmp, "root")
        self.sv = os.path.join(self.tmp, "sv")
        os.makedirs(os.path.join(self.root, "docs"))
        os.makedirs(self.sv)
        os.symlink(os.path.join(self.tmp, "gone"), os.path.join(self.root, "dangling"))

    def tearDown(self):
        shutil.rmtree(self.tmp)

    def run_one(self, kind, value):
        return ov.run_check({"topic": "t", "type": kind, "value": value}, self.root, self.sv)

    def test_path_relative_absolute_missing_dangling(self):
        self.assertEqual(self.run_one("path", "docs/")["state"], "ok")
        self.assertEqual(self.run_one("path", self.tmp)["state"], "ok")
        r = self.run_one("path", "nope.conf")
        self.assertEqual((r["state"], r["detail"]), ("fail", "missing: " + ov.tilde(os.path.join(self.root, "nope.conf"))))
        r = self.run_one("path", "dangling")
        self.assertEqual(r["state"], "fail")
        self.assertTrue(r["detail"].startswith("dangling link: "), r["detail"])
        self.assertEqual(self.run_one("path", "")["state"], "fail")

    def test_sv_missing_and_bad_names(self):
        r = self.run_one("sv", "nosuch")
        self.assertEqual(r["state"], "fail")
        self.assertIn("doesn't exist", r["detail"])
        for bad in ("../etc", "", "a/b", ".hidden"):
            self.assertEqual(self.run_one("sv", bad)["state"], "fail", bad)

    def test_proc(self):
        procs = {"iwd": [612], "a-very-long-nam": [7]}
        self.assertEqual(ov.check_proc("iwd", procs)[:2], ("ok", "running (pid 612)"))
        # comm keeps 15 chars, so a longer name matches its truncated comm
        self.assertEqual(ov.check_proc("a-very-long-name-here", procs)[0], "ok")
        self.assertEqual(ov.check_proc("chronyd", procs)[:2], ("fail", "no process named chronyd"))
        for bad in ("", "a b", "../x", "-x"):
            self.assertEqual(ov.check_proc(bad, procs)[0], "fail", bad)
        # through run_check, with a real /proc scan: this test's own process
        self.assertEqual(self.run_one("proc", ov.read("/proc/self/comm"))["state"], "ok")

    def test_enabled(self):
        sdir = os.path.join(self.tmp, "service")
        os.makedirs(os.path.join(self.tmp, "etc-sv", "iwd"))
        os.makedirs(sdir)
        os.symlink(os.path.join(self.tmp, "etc-sv", "iwd"), os.path.join(sdir, "iwd"))
        os.symlink(os.path.join(self.tmp, "etc-sv", "gone"), os.path.join(sdir, "gone"))
        state, detail, cmd = ov.check_enabled("iwd", sdir)
        self.assertEqual(state, "ok")
        self.assertIn("etc-sv/iwd", detail)
        self.assertEqual(cmd, "test -e " + os.path.join(sdir, "iwd"))
        self.assertIn("doesn't exist", ov.check_enabled("sshd", sdir)[1])
        self.assertTrue(ov.check_enabled("gone", sdir)[1].startswith("dangling link: "))
        for bad in ("", "../etc", ".hidden", "a/b"):
            self.assertEqual(ov.check_enabled(bad, sdir)[0], "fail", bad)

    @unittest.skipUnless(shutil.which("xbps-query"), "not an xbps system")
    def test_pkg(self):
        state, detail, _ = ov.check_pkg("python3")
        self.assertEqual(state, "ok")
        self.assertTrue(detail.startswith("installed: python3-"), detail)
        self.assertEqual(ov.check_pkg("no-such-package-zz")[:2], ("fail", "not installed"))
        for bad in ("", "a b", "-x", "x;y"):
            self.assertEqual(ov.check_pkg(bad)[0], "fail", bad)

    def test_fresh(self):
        f = os.path.join(self.tmp, "last-ok")
        open(f, "w").close()
        now = time.time()
        os.utime(f, (now - 3600, now - 3600))
        state, detail, cmd = ov.check_fresh(f + " 48h", self.root, now)
        self.assertEqual(state, "ok")
        self.assertIn("(limit 48h)", detail)
        self.assertEqual(cmd, "stat -c %y " + ov.tilde(f))
        os.utime(f, (now - 3 * 86400, now - 3 * 86400))
        state, detail, _ = ov.check_fresh(f + " 48h", self.root, now)
        self.assertEqual(state, "fail")
        self.assertTrue(detail.startswith("stale: "), detail)
        self.assertEqual(ov.check_fresh(f + " 4d", self.root, now)[0], "ok")
        self.assertEqual(ov.check_fresh(f + " 30m", self.root, now)[0], "fail")
        self.assertTrue(ov.check_fresh("nope 1d", self.root, now)[1].startswith("missing: "))
        for bad in ("", f, f + " 48", f + " 2w", f + " 1h extra", f + " -1h"):
            self.assertEqual(ov.check_fresh(bad, self.root, now)[0], "fail", bad)
        # an mtime in the future (RTC reset to 2023 -> now is behind) is a problem
        os.utime(f, (now + 86400, now + 86400))
        state, detail, _ = ov.check_fresh(f + " 48h", self.root, now)
        self.assertEqual(state, "fail")
        self.assertIn("in the future", detail)
        os.utime(f, (now + 60, now + 60))   # a little skew is fine
        self.assertEqual(ov.check_fresh(f + " 48h", self.root, now)[0], "ok")
        # relative paths resolve under the root, like path:
        self.assertEqual(self.run_one("fresh", "docs 1d")["state"], "ok")

    def test_unknown_type_is_reported_not_raised(self):
        r = self.run_one("cmd", "true")
        self.assertEqual((r["state"], r["detail"]), ("unknown", "unknown check type 'cmd'"))
        r = ov.run_check({}, self.root, self.sv)
        self.assertEqual(r["state"], "unknown")

    def test_order_kept_and_empty(self):
        items = [{"topic": str(i), "type": "path", "value": "docs" if i % 2 else "nope"} for i in range(20)]
        res = ov.run_checks(items, self.root, self.sv)
        self.assertEqual([r["topic"] for r in res], [str(i) for i in range(20)])
        self.assertEqual([r["state"] for r in res], ["fail", "ok"] * 10)
        self.assertEqual(ov.run_checks([], self.root, self.sv), [])

    @unittest.skipUnless(shutil.which("runsv") and shutil.which("sv"), "runit not installed")
    def test_sv_real_runsv_up_then_down(self):
        svc = os.path.join(self.sv, "dummy")
        os.makedirs(svc)
        with open(os.path.join(svc, "run"), "w") as f:
            f.write("#!/bin/sh\nexec sleep 300\n")
        os.chmod(os.path.join(svc, "run"), 0o755)
        # Not watched by runsv yet: sv can't read supervise/ -> fail with its line.
        self.assertEqual(self.run_one("sv", "dummy")["state"], "fail")
        runsv = subprocess.Popen(["runsv", svc], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        try:
            for _ in range(50):
                if self.run_one("sv", "dummy")["state"] == "ok":
                    break
                time.sleep(0.1)
            r = self.run_one("sv", "dummy")
            self.assertEqual(r["state"], "ok")
            self.assertTrue(r["detail"].startswith("up "), r["detail"])
            subprocess.run(["sv", "down", svc], capture_output=True)
            r = self.run_one("sv", "dummy")
            self.assertEqual(r["state"], "fail")
            self.assertTrue(r["detail"].startswith("down: "), r["detail"])
        finally:
            subprocess.run(["sv", "exit", svc], capture_output=True)
            runsv.wait(timeout=5)


class Cli(unittest.TestCase):
    def call(self, *argv):
        buf = io.StringIO()
        with redirect_stdout(buf):
            code = ov.main(list(argv))
        return code, json.loads(buf.getvalue())

    def test_bad_json(self):
        code, out = self.call("checks", "{not json")
        self.assertEqual(code, 2)
        self.assertIn("bad checks JSON", out["error"])
        code, out = self.call("checks", '{"a": 1}')
        self.assertEqual(code, 2)

    def test_non_dict_items_skipped(self):
        code, out = self.call("checks", '[1, "x", {"topic": "t", "type": "path", "value": "/"}]')
        self.assertEqual(code, 0)
        self.assertEqual(len(out["results"]), 1)

    def test_glance_shape(self):
        code, out = self.call("glance")
        self.assertEqual(code, 0)
        labels = [t["label"] for t in out["tiles"]]
        for want in ("Host", "Kernel", "Uptime", "Session", "Memory", "Disk /"):
            self.assertIn(want, labels)
        for t in out["tiles"]:
            self.assertEqual(set(t), {"label", "value", "sub", "tone"})
        self.assertIn("git", out)

    def test_glance_git_error_is_calm(self):
        tmp = tempfile.mkdtemp()
        try:
            g = ov.git_state(tmp)
            self.assertIn("error", g)
        finally:
            shutil.rmtree(tmp)


if __name__ == "__main__":
    unittest.main()
