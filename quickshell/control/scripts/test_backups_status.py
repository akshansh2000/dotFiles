"""Tests for backups-status.py (2026-12-08). Fixtures only: no root, no
tailscale, no real lock. Run: python3 -I -B test_backups_status.py"""
import importlib.util, json, os, shutil, tempfile, unittest

HERE = os.path.dirname(os.path.abspath(__file__))
spec = importlib.util.spec_from_file_location("bs", os.path.join(HERE, "backups-status.py"))
bs = importlib.util.module_from_spec(spec)
spec.loader.exec_module(bs)

TS = json.dumps({"BackendState": "Running", "Peer": {
    "k1": {"HostName": "Some-Mac-mini", "DNSName": "mac-mini.tail0000.ts.net.", "Online": True,
           "LastSeen": "0001-01-01T00:00:00Z"},
    "k2": {"HostName": "localhost", "DNSName": "iphone.tail0000.ts.net.", "Online": False,
           "LastSeen": "2026-12-08T05:00:00Z"}}})
ENV = "RESTIC_REPOSITORY='sftp:me@mac-mini.tail0000.ts.net:/Users/me/Library/Mobile Documents/x'\n"


class Base(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.mkdtemp()
        self.status = os.path.join(self.tmp, "status.json")
        self.lock = os.path.join(self.tmp, "backup.lock")
        self.env = os.path.join(self.tmp, "env")
        self.log = os.path.join(self.tmp, "current")
        self.locks = os.path.join(self.tmp, "locks")
        open(self.lock, "w").close()
        with open(self.env, "w") as f:
            f.write(ENV)
        self.set_locks(None)

    def tearDown(self):
        shutil.rmtree(self.tmp)

    def key(self):
        st = os.stat(self.lock)
        return f"{os.major(st.st_dev):02x}:{os.minor(st.st_dev):02x}:{st.st_ino}"

    def set_locks(self, pid):
        with open(self.locks, "w") as f:
            f.write("1: POSIX  ADVISORY  WRITE 99 00:1a:1 0 EOF\n")
            if pid:
                f.write(f"71: FLOCK  ADVISORY  WRITE {pid} {self.key()} 0 EOF\n")
                f.write(f"71: -> FLOCK  ADVISORY  WRITE 4242 {self.key()} 0 EOF\n")

    def write_status(self, **kw):
        with open(self.status, "w") as f:
            json.dump(dict({"schema": 1}, **kw), f)

    def build(self, now=None):
        return bs.build(self.status, self.lock, self.env, self.log, now=now,
                        locks_path=self.locks, ts_json=TS, procs={"snooze"}, next_live="")


class TestState(Base):
    def test_never_run(self):
        r = self.build()
        self.assertEqual((r["state"], r["status"], r["error"]), ("never", None, ""))

    def test_unreadable_json(self):
        with open(self.status, "w") as f:
            f.write("{half")
        r = self.build()
        self.assertEqual(r["state"], "unknown")
        self.assertIn("can't read", r["error"])

    def test_ok_and_ages(self):
        now = bs.parse_time("2026-12-08T13:00:00+05:30")
        self.write_status(result="ok", phase="done", started="2026-12-08T12:49:00+05:30",
                          last_ok="2026-12-08T12:49:22+05:30", next_run="2026-12-08T16:00:00+05:30",
                          icloud_synced_at="2026-12-08T12:49:45+05:30")
        r = self.build(now)
        self.assertEqual(r["state"], "ok")
        self.assertEqual(r["ages"]["started_s"], 660)
        self.assertEqual(r["ages"]["last_ok_s"], 638)
        self.assertEqual(r["ages"]["next_in_s"], 3 * 3600)
        self.assertIsNone(r["quiet_s"])
        self.assertEqual(r["lock_pid"], 0)

    def test_running_with_lock(self):
        now = bs.parse_time("2026-12-08T16:01:00+05:30")
        self.write_status(result="running", phase="backup", updated="2026-12-08T16:00:30+05:30")
        self.set_locks(5528)
        r = self.build(now)
        self.assertEqual((r["state"], r["lock_pid"], r["quiet_s"]), ("running", 5528, 30))

    def test_running_without_lock_is_interrupted(self):
        self.write_status(result="running", phase="backup", updated="2026-12-08T16:00:30+05:30")
        r = self.build()
        self.assertEqual(r["state"], "interrupted")

    def test_settle_after_ok_keeps_ok_and_tracks_quiet(self):
        now = bs.parse_time("2026-12-08T16:20:00+05:30")
        self.write_status(result="ok", phase="settle", updated="2026-12-08T16:00:00+05:30")
        self.set_locks(5528)
        r = self.build(now)
        self.assertEqual((r["state"], r["quiet_s"]), ("ok", 1200))

    def test_failed_and_skipped_pass_through(self):
        for res in ("failed", "skipped"):
            self.write_status(result=res, error="x")
            self.assertEqual(self.build()["state"], res)

    def test_missing_lock_file_means_free(self):
        os.remove(self.lock)
        self.write_status(result="running")
        r = self.build()
        self.assertEqual((r["lock_pid"], r["state"]), (0, "interrupted"))


class TestParts(Base):
    def test_parse_time(self):
        self.assertEqual(bs.parse_time("2026-12-08T12:49:02.633121902+05:30"),
                         bs.parse_time("2026-12-08T12:49:02.633121+05:30"))
        self.assertEqual(bs.parse_time("2026-12-08T07:19:22Z"), bs.parse_time("2026-12-08T12:49:22+05:30"))
        for bad in (None, "", "yesterday", 5):
            self.assertIsNone(bs.parse_time(bad))

    def test_repo_host(self):
        self.assertEqual(bs.repo_host(self.env), "mac-mini.tail0000.ts.net")
        with open(self.env, "w") as f:
            f.write('export RESTIC_REPOSITORY="sftp:host.example:/srv/r"\n')
        self.assertEqual(bs.repo_host(self.env), "host.example")
        with open(self.env, "w") as f:
            f.write("RESTIC_REPOSITORY=/local/repo\n")
        self.assertEqual(bs.repo_host(self.env), "")
        self.assertEqual(bs.repo_host(os.path.join(self.tmp, "nope")), "")

    def test_mac_state(self):
        m = bs.mac_state("mac-mini.tail0000.ts.net", TS)
        self.assertEqual((m["online"], m["error"]), (True, ""))
        m = bs.mac_state("iphone", TS)
        self.assertEqual(m["online"], False)
        m = bs.mac_state("pi", TS)
        self.assertIsNone(m["online"])
        self.assertIn("isn't a peer", m["error"])
        self.assertIn("no JSON", bs.mac_state("x", "garbage")["error"])
        m = bs.mac_state("x", json.dumps({"BackendState": "Stopped"}))
        self.assertEqual((m["online"], m["error"]), (False, "tailscale is Stopped"))
        self.assertIn("no sftp host", bs.mac_state("", TS)["error"])

    def test_log_runs_newest_first_utc(self):
        with open(self.log, "w") as f:
            f.write("2026-12-07_10:30:00.10000 backup: failed: Mac unreachable\n"
                    "garbage line\n"
                    "2026-12-08_07:19:45.76595 backup: ok: b4685b77 +28980292 bytes\n")
        runs = bs.log_runs(self.log)
        self.assertEqual([r["text"] for r in runs],
                         ["backup: ok: b4685b77 +28980292 bytes", "backup: failed: Mac unreachable"])
        self.assertEqual(runs[0]["time"], bs.parse_time("2026-12-08T07:19:45Z"))
        self.assertEqual(bs.log_runs(os.path.join(self.tmp, "nope")), [])

    def test_last_prune_file_age(self):
        p = os.path.join(self.tmp, "last-prune")
        r = bs.build(self.status, self.lock, self.env, self.log, locks_path=self.locks,
                     ts_json=TS, procs=set(), prune_path=p)
        self.assertNotIn("last_prune_file_s", r["ages"])
        open(p, "w").close()
        now = os.stat(p).st_mtime + 3600
        r = bs.build(self.status, self.lock, self.env, self.log, now=now, locks_path=self.locks,
                     ts_json=TS, procs=set(), prune_path=p)
        self.assertEqual(r["ages"]["last_prune_file_s"], 3600)

    def test_next_run_live_wins_over_stale_file(self):
        now = bs.parse_time("2026-12-08T14:00:00+05:30")
        self.write_status(result="ok", next_run="2026-12-08T16:00:00+05:30")
        r = bs.build(self.status, self.lock, self.env, self.log, now=now, locks_path=self.locks,
                     ts_json=TS, procs=set(), next_live="2026-12-08T15:00:00+05:30")
        self.assertEqual((r["next_run"], r["ages"]["next_in_s"]), ("2026-12-08T15:00:00+05:30", 3600))
        r = self.build(now)   # no live answer: the file's value
        self.assertEqual((r["next_run"], r["ages"]["next_in_s"]), ("2026-12-08T16:00:00+05:30", 7200))

    def test_snooze_options(self):
        argv = ["snooze", "-H15", "-s", "1d", "-t", "/var/lib/backup/last-ok", "/usr/local/libexec/backup/backup", "run"]
        self.assertEqual(bs.snooze_options(argv), ["-H15", "-s", "1d", "-t", "/var/lib/backup/last-ok"])
        self.assertEqual(bs.snooze_options(["snooze", "-v", "-H", "3", "cmd"]), ["-v", "-H", "3"])
        self.assertIsNone(bs.snooze_options(["snooze", "-H15"]))       # no command
        self.assertIsNone(bs.snooze_options(["snooze", "-t"]))         # value missing

    def test_next_slot_parses_snooze_n(self):
        class P:
            stdout = "2026-12-08T15:00:00+0530 Tue  0d  0h 16m 31s \n2026-12-09T15:00:00+0530 Wed\n"
        calls = []
        def run(cmd, **kw):
            calls.append(cmd)
            return P()
        argv = ["snooze", "-H15", "-s", "1d", "x/backup", "run"]
        self.assertEqual(bs.next_slot(argv, run), "2026-12-08T15:00:00+05:30")
        self.assertEqual(calls[0], ["snooze", "-n", "-H15", "-s", "1d"])
        self.assertEqual(bs.next_slot(None, run), "")

    def test_waiting(self):
        self.assertTrue(self.build()["waiting"])
        r = bs.build(self.status, self.lock, self.env, self.log, locks_path=self.locks,
                     ts_json=TS, procs=set())
        self.assertFalse(r["waiting"])


if __name__ == "__main__":
    unittest.main()
