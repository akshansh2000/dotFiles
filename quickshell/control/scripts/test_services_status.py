#!/usr/bin/env python3
"""Tests for services-status.py (Control centre, Services section).

Run: python3 -I ~/.config/quickshell/control/scripts/test_services_status.py -v
"""
import importlib.util, os, shutil, struct, sys, tempfile, unittest

sys.dont_write_bytecode = True   # no __pycache__ next to the scripts

HERE = os.path.dirname(os.path.abspath(__file__))
spec = importlib.util.spec_from_file_location("services_status", os.path.join(HERE, "services-status.py"))
ss = importlib.util.module_from_spec(spec)
spec.loader.exec_module(ss)


def status_bytes(unix, pid, state, want=b"u", paused=0, term=0):
    return (struct.pack(">Q", unix + ss.TAI_OFFSET) + b"\0\0\0\0" + struct.pack("<I", pid)
            + bytes([paused]) + want + bytes([term, state]))


class Decode(unittest.TestCase):
    def test_real_mako_status(self):
        # supervise/status of ~/.local/sv/mako on 2026-12-03 (sv: "run: (pid 1545)")
        raw = bytes.fromhex("400000006b0b3f5a11ffc7cc0906000000750001")
        st = ss.decode_status(raw, now=0x6b0b3f5a - 10 + 100)
        self.assertEqual(st["state"], "run")
        self.assertEqual(st["pid"], 1545)
        self.assertEqual(st["want"], "up")
        self.assertEqual(st["since"], 100)

    def test_down_has_no_pid(self):
        st = ss.decode_status(status_bytes(1000, 77, 0, want=b"d"), now=1005)
        self.assertEqual((st["state"], st["pid"], st["want"], st["since"]), ("down", 0, "down", 5))

    def test_finish_and_short(self):
        self.assertEqual(ss.decode_status(status_bytes(1, 5, 2), now=2)["state"], "finish")
        self.assertIsNone(ss.decode_status(b"\0" * 19))


class UserTree(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, self.tmp)

    def svc(self, name, status=None, reader=False, down=False, log=None):
        d = os.path.join(self.tmp, name)
        os.makedirs(os.path.join(d, "supervise"))
        open(os.path.join(d, "run"), "w").close()
        if down:
            open(os.path.join(d, "down"), "w").close()
        if log:
            os.makedirs(os.path.join(d, "log", os.path.dirname(log)), exist_ok=True)
            open(os.path.join(d, "log", log), "w").close()
        if status is not None:
            ok = os.path.join(d, "supervise", "ok")
            os.mkfifo(ok)
            with open(os.path.join(d, "supervise", "status"), "wb") as f:
                f.write(status)
            if reader:   # stands in for runsv holding supervise/ok open
                fd = os.open(ok, os.O_RDONLY | os.O_NONBLOCK)
                self.addCleanup(os.close, fd)
        return d

    def test_states(self):
        self.svc("a-running", status_bytes(100, 42, 1), reader=True)
        self.svc("b-stale", status_bytes(100, 42, 1), reader=False)   # runsv gone
        self.svc("c-never", None)
        self.svc("d-down", status_bytes(100, 0, 0, want=b"d"), reader=True, down=True)
        got = {s["name"]: s for s in ss.user_services(self.tmp, "/shared.log", now=160)}
        self.assertEqual((got["a-running"]["state"], got["a-running"]["pid"], got["a-running"]["since"]),
                         ("run", 42, 60))
        self.assertEqual(got["b-stale"]["state"], "unsupervised")
        self.assertEqual(got["c-never"]["state"], "unsupervised")
        self.assertEqual(got["d-down"]["state"], "down")
        self.assertTrue(got["d-down"]["normallyDown"])

    def test_logs(self):
        self.svc("own", log="main/current")
        self.svc("shared")
        got = {s["name"]: s for s in ss.user_services(self.tmp, "/shared.log")}
        self.assertTrue(got["own"]["hasLog"])
        self.assertEqual(got["own"]["log"], os.path.join(self.tmp, "own", "log", "main", "current"))
        self.assertFalse(got["shared"]["hasLog"])
        self.assertEqual(got["shared"]["log"], "/shared.log")

    def test_missing_dir(self):
        self.assertIsNone(ss.user_services(os.path.join(self.tmp, "nope"), "/x"))


class SystemTree(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, self.tmp)
        self.sv = os.path.join(self.tmp, "service")
        self.run = os.path.join(self.tmp, "run")
        os.makedirs(self.sv)
        for name in ("sshd", "elogind", "iwd", "dead"):
            d = os.path.join(self.sv, name)
            os.makedirs(os.path.join(d, "log"))
            sup = os.path.join(self.run, "supervise." + name)
            os.makedirs(sup)
            os.symlink(sup, os.path.join(d, "supervise"))
            with open(os.path.join(d, "log", "run"), "w") as f:
                f.write("#!/bin/sh\nexec vlogger -t %s -p daemon\n" % name)
            os.utime(sup, (1000, 1000))
        os.utime(os.path.join(self.run, "supervise.elogind"), (1998, 1998))

    def p(self, ppid, argv, uid=0, start=0, comm=None):
        return {"ppid": ppid, "argv": argv, "uid": uid, "start": start,
                "comm": comm or os.path.basename(argv[0])}

    def test_tree(self):
        procs = {
            10: self.p(1, ["runsvdir", "-P", "/run/runit/runsvdir/current"]),
            11: self.p(10, ["runsv", "sshd"]),
            12: self.p(11, ["vlogger", "-t", "sshd", "-p", "daemon"]),
            13: self.p(11, ["/usr/bin/sshd", "-D"], start=1500),
            20: self.p(10, ["runsv", "elogind"]),
            21: self.p(20, ["vlogger", "-t", "elogind"]),
            30: self.p(10, ["runsv", "iwd"]),
            31: self.p(30, ["vlogger", "-t", "iwd"]),
            90: self.p(1, ["elogind-daemon"], start=900, comm="elogind-daemon"),
            # a user's runsv with the same name must not count
            50: self.p(1, ["runsvdir", "/home/u/.local/sv"], uid=1000),
            51: self.p(50, ["runsv", "dead"], uid=1000),
            52: self.p(51, ["dead"], uid=1000),
        }
        got = {s["name"]: s for s in ss.system_services(self.sv, procs, now=2000)}
        self.assertEqual((got["sshd"]["state"], got["sshd"]["pid"], got["sshd"]["since"]), ("run", 13, 500))
        self.assertEqual(got["sshd"]["logger"], "vlogger -t sshd -p daemon")
        self.assertEqual(got["sshd"]["changed"], 1000)
        self.assertEqual(got["elogind"]["state"], "restarting")   # changed 2 s ago, no child
        self.assertEqual(got["elogind"]["outside"], 90)
        self.assertEqual(got["iwd"]["state"], "down")             # supervised, no child, long ago
        self.assertEqual(got["dead"]["state"], "unsupervised")

    def test_young_child_after_change_is_restarting(self):
        procs = {
            10: self.p(1, ["runsvdir", "-P", "/x"]),
            20: self.p(10, ["runsv", "elogind"]),
            22: self.p(20, ["/bin/sh", "./run"], start=1999),
        }
        got = {s["name"]: s for s in ss.system_services(self.sv, procs, now=2000)}
        self.assertEqual(got["elogind"]["state"], "restarting")


class Drift(unittest.TestCase):
    def test_drift(self):
        with tempfile.NamedTemporaryFile("w", delete=False) as f:
            f.write("a\nb\nc\n")
        self.addCleanup(os.unlink, f.name)
        d = ss.drift(f.name, ["a", "c", "tailscaled"])
        self.assertEqual((d["notListed"], d["notEnabled"]), (["tailscaled"], ["b"]))
        self.assertFalse(ss.drift(f.name + ".nope", ["a"])["ok"])


if __name__ == "__main__":
    unittest.main()
