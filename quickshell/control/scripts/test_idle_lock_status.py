#!/usr/bin/env python3
"""Tests for idle-lock-status.py (Control centre, Idle, lock & lid section).

Run: python3 -I -B ~/.config/quickshell/control/scripts/test_idle_lock_status.py -v
"""
import importlib.util, os, shutil, sys, tempfile, unittest

sys.dont_write_bytecode = True   # no __pycache__ next to the scripts

HERE = os.path.dirname(os.path.abspath(__file__))
spec = importlib.util.spec_from_file_location("idle_lock_status", os.path.join(HERE, "idle-lock-status.py"))
il = importlib.util.module_from_spec(spec)
spec.loader.exec_module(il)

# ~/.local/sv/swayidle/run as of 2026-12-07, comments shortened
LADDER = r'''#!/bin/sh
# The idle LADDER only - dim, blank, lock-on-idle.
#   5 min   dim the panel
# relying on ~ expansion there is a needless dependency on the shell it picks.
exec swayidle -w \
	timeout 300  "$HOME/.config/river/idle.sh dim"  resume "$HOME/.config/river/idle.sh undim" \
	timeout 600  "$HOME/.config/river/idle.sh off"  resume "$HOME/.config/river/idle.sh on" \
	timeout 1800 "$HOME/.config/waylock/lock.sh"
'''
SLEEP = r'''#!/bin/sh
# This service has no `timeout` clauses at all, so it never reacts to idleness
exec swayidle -w \
	before-sleep "$HOME/.config/waylock/lock.sh" \
	after-resume "$HOME/.config/river/idle.sh kbd-restore"
'''

LOGIND = """[Login]
#HandleSuspendKey=suspend
#HandleLidSwitch=suspend
HandleLidSwitchExternalPower=ignore
#HandleLidSwitchDocked=ignore
#HoldoffTimeoutSec=30s
#IdleAction=ignore
"""


class Ladder(unittest.TestCase):
    def test_real_ladder(self):
        d = il.parse_ladder(LADDER)
        self.assertEqual(d["error"], "")
        self.assertEqual([s["after"] for s in d["steps"]], [300, 600, 1800])
        self.assertEqual([s["label"] for s in d["steps"]], ["dim the panel", "panel + keyboard backlight off", "lock (waylock)"])
        self.assertEqual(d["steps"][0]["resume"], "$HOME/.config/river/idle.sh undim")
        self.assertEqual(d["steps"][2]["resume"], "")
        self.assertEqual(d["flags"], ["-w"])

    def test_changed_timeout_and_order(self):
        d = il.parse_ladder('exec swayidle timeout 900 "lock.sh" timeout 120 "x/idle.sh dim"\n')
        self.assertEqual([(s["after"], s["label"]) for s in d["steps"]], [(120, "dim the panel"), (900, "lock (waylock)")])

    def test_sleep_hooks(self):
        d = il.parse_ladder(SLEEP)
        self.assertEqual(d["steps"], [])
        self.assertEqual([(h["event"], h["label"]) for h in d["hooks"]],
                         [("before-sleep", "lock (waylock)"), ("after-resume", "re-apply the keyboard backlight")])

    def test_errors(self):
        self.assertEqual(il.parse_ladder("#!/bin/sh\nexit 0\n")["error"], "no `swayidle` line found")
        self.assertIn("not a number", il.parse_ladder('exec swayidle timeout soon "x"\n')["error"])
        self.assertIn("unexpected", il.parse_ladder('exec swayidle bogus\n')["error"])


class Holders(unittest.TestCase):
    def test_replay(self):
        log = "\n".join([
            "exported org.freedesktop.ScreenSaver on /ScreenSaver, /org/freedesktop/ScreenSaver",
            "inhibit #1 from firefox (Playing video) [:1.46]",
            "some other service's line: inhibit nothing",
            "inhibit #2 from firefox (Playing audio) [:1.46]",
            "inhibit #3 from Control centre (Keep awake) [:1.90]",
            "uninhibit #1 from firefox",
            "2026-12-07 14:51:30 - [Line 204] Failed to send sleep inhibit signal: ...",
        ])
        hs = il.inhibit_holders(log)
        self.assertEqual([(h["cookie"], h["app"], h["reason"]) for h in hs],
                         [(2, "firefox", "Playing audio"), (3, "Control centre", "Keep awake")])
        hs = il.inhibit_holders(log + "\ncaller :1.46 disappeared, releasing 1 inhibit(s)")
        self.assertEqual([h["cookie"] for h in hs], [3])

    def test_restart_resets_and_unknown(self):
        log = "inhibit #1 from a (b) [:1.1]\nexported org.freedesktop.ScreenSaver on /ScreenSaver\n"
        self.assertEqual(il.inhibit_holders(log), [])
        self.assertIsNone(il.inhibit_holders("inhibit #1 from a (b) [:1.1]\n"))


class Logind(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, self.tmp)
        self.conf = os.path.join(self.tmp, "logind.conf")
        with open(self.conf, "w") as f:
            f.write(LOGIND)

    def props(self, **over):
        p = {"HandleLidSwitch": "suspend", "HandleLidSwitchExternalPower": "ignore", "HandleLidSwitchDocked": "ignore",
             "HoldoffTimeoutUSec": 30000000, "HandleSuspendKey": "suspend", "HandlePowerKey": "poweroff",
             "IdleAction": "ignore", "LidClosed": False, "OnExternalPower": True, "Docked": False}
        p.update(over)
        return p

    def test_changed_default_and_rule(self):
        d = il.logind(self.conf, self.conf + ".d", self.props())
        rows = {r["key"]: r for r in d["settings"]}
        ext = rows["HandleLidSwitchExternalPower"]
        # unset in the defaults list: it follows HandleLidSwitch
        self.assertEqual((ext["live"], ext["default"], ext["set"], ext["changed"], ext["pending"]),
                         ("ignore", "suspend", "ignore", True, False))
        self.assertEqual(rows["HoldoffTimeoutSec"]["live"], "30s")
        self.assertFalse(rows["HoldoffTimeoutSec"]["changed"])
        self.assertEqual(rows["LidSwitchIgnoreInhibited"]["live"], "")   # no login1 property
        self.assertEqual((d["lidRule"], d["lidAction"]), ("HandleLidSwitchExternalPower", "ignore"))
        d = il.logind(self.conf, self.conf + ".d", self.props(OnExternalPower=False))
        self.assertEqual((d["lidRule"], d["lidAction"]), ("HandleLidSwitch", "suspend"))
        d = il.logind(self.conf, self.conf + ".d", self.props(Docked=True))
        self.assertEqual(d["lidRule"], "HandleLidSwitchDocked")

    def test_dropin_and_pending(self):
        os.makedirs(self.conf + ".d")
        with open(os.path.join(self.conf + ".d", "10-lid.conf"), "w") as f:
            f.write("[Login]\nHandleLidSwitch=hibernate\n")
        d = il.logind(self.conf, self.conf + ".d", self.props())
        row = next(r for r in d["settings"] if r["key"] == "HandleLidSwitch")
        self.assertEqual((row["set"], row["changed"], row["pending"]), ("hibernate", True, True))
        self.assertEqual(len(d["dropins"]), 1)

    def test_unreachable(self):
        d = il.logind(self.conf, self.conf + ".d", None)
        self.assertEqual((d["lidRule"], d["live"]), ("", {}))


class Sleep(unittest.TestCase):
    def test_sleep_state(self):
        tmp = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, tmp)
        sysp, proc = os.path.join(tmp, "sys"), os.path.join(tmp, "proc")
        os.makedirs(sysp)
        os.makedirs(proc)
        for name, text in [(os.path.join(sysp, "mem_sleep"), "[s2idle]\n"), (os.path.join(sysp, "state"), "freeze mem disk\n"),
                           (os.path.join(proc, "swaps"), "Filename Type Size Used Priority\n/dev/nvme0n1p6 partition 33554428 0 -2\n"),
                           (os.path.join(proc, "meminfo"), "MemTotal:       15761408 kB\n"),
                           (os.path.join(proc, "cmdline"), "BOOT_IMAGE=/boot/vmlinuz ro console=tty12\n")]:
            with open(name, "w") as f:
                f.write(text)
        s = il.sleep_state(sysp, proc)
        self.assertEqual((s["memSleep"], s["current"], s["resume"]), (["s2idle"], "s2idle", False))
        self.assertEqual(s["swap"], 33554428 * 1024)
        self.assertGreater(s["swap"], s["ram"])


class PidFiles(unittest.TestCase):
    def test_pid_alive(self):
        tmp = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, tmp)
        pf = os.path.join(tmp, "x.pid")
        self.assertEqual(il.pid_alive(pf), 0)                      # no file
        with open(pf, "w") as f:
            f.write(f"{os.getpid()}\n")
        self.assertEqual(il.pid_alive(pf), os.getpid())
        self.assertEqual(il.pid_alive(pf, comm="swayidle"), 0)     # reused pid, wrong program
        self.assertEqual(il.pid_alive(pf, needle="test_idle_lock_status"), os.getpid())


if __name__ == "__main__":
    unittest.main()
