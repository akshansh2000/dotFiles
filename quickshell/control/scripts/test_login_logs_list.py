#!/usr/bin/env python3
"""Tests for login-logs-list.py (Control centre, Login & logs section).

Run: python3 -I ~/.config/quickshell/control/scripts/test_login_logs_list.py -v
"""
import importlib.util, os, shutil, sys, tempfile, unittest

sys.dont_write_bytecode = True   # no __pycache__ next to the scripts
HERE = os.path.dirname(os.path.abspath(__file__))
spec = importlib.util.spec_from_file_location("login_logs_list", os.path.join(HERE, "login-logs-list.py"))
ll = importlib.util.module_from_spec(spec)
spec.loader.exec_module(ll)


class SocklogNote(unittest.TestCase):
    # the shipped socklog-void configs, as found in /var/log/socklog/*/config
    def test_shipped_configs(self):
        cases = {
            "!syslog-stripdate\n-*\n+daemon.*\n": "daemon.*",
            "!syslog-stripdate\n-auth.*\n-authpriv.*\n": "all but auth.* authpriv.*",
            "-*\n+kern.*\n": "kern.*",
            "-*\n# uncomment to output logs to tty12\n#e*\n": "inert (-*)",
            "!syslog-stripdate\n-*\n+*.info:*\n+*.warn:*\n-auth.*\n": "*.info:* *.warn:*  minus auth.*",
            "": "all",
        }
        for cfg, want in cases.items():
            self.assertEqual(ll.socklog_note(cfg), want, cfg)


class Files(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, self.tmp)

    def write(self, rel, text):
        p = os.path.join(self.tmp, rel)
        os.makedirs(os.path.dirname(p), exist_ok=True)
        with open(p, "w") as f:
            f.write(text)
        return p

    def test_sessions_from_river_log_headers(self):
        self.write("river/river.log", "=== session start 2026-11-29 02:23:35 +0530\n=== cmd: river\n")
        self.write("river/river.log.1", "=== session start 2026-11-28 00:47:56 +0530\n")
        self.write("river/river.log.2", "no header (older wrapper)\n")
        got = ll.sessions(self.tmp)
        self.assertEqual([s["start"] for s in got], ["2026-11-29 02:23:35 +0530", "2026-11-28 00:47:56 +0530"])

    def test_greetd_config(self):
        p = self.write("config.toml", '# comment with command = "nope"\n[terminal]\nvt = 1\n\n'
                       '[default_session]\ncommand = "tuigreet --cmd river --session-wrapper '
                       '/home/u/.config/river/session-wrapper.sh --power-reboot \'loginctl reboot\'"\n'
                       'user = "_greeter"\n')
        f = ll.greetd_config(p)
        self.assertTrue(f["readable"])
        self.assertEqual((f["vt"], f["user"]), ("1", "_greeter"))
        self.assertTrue(f["command"].startswith("tuigreet --cmd river"))
        self.assertTrue(f["command"].endswith("'loginctl reboot'"))
        self.assertEqual(f["wrapper"], "/home/u/.config/river/session-wrapper.sh")

    def test_greetd_unreadable(self):
        f = ll.greetd_config(os.path.join(self.tmp, "nope.toml"))
        self.assertFalse(f["readable"])

    def test_entry_stats(self):
        p = self.write("a.log", "x\n")
        e = ll.entry("a", p)
        self.assertEqual((e["exists"], e["readable"], e["size"]), (True, True, 2))
        e = ll.entry("b", os.path.join(self.tmp, "missing.log"))
        self.assertEqual((e["exists"], e["readable"], e["size"]), (False, False, -1))


if __name__ == "__main__":
    unittest.main()
