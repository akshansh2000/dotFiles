#!/usr/bin/env python3
"""Tests for keybindings-list.py (Control centre, Keybindings section).

Run: python3 -I -B ~/.config/quickshell/control/scripts/test_keybindings_list.py -v
"""
import importlib.util, json, os, subprocess, sys, tempfile, unittest

sys.dont_write_bytecode = True   # no __pycache__ next to the scripts

HERE = os.path.dirname(os.path.abspath(__file__))
SCRIPT = os.path.join(HERE, "keybindings-list.py")
spec = importlib.util.spec_from_file_location("keybindings_list", SCRIPT)
kl = importlib.util.module_from_spec(spec)
spec.loader.exec_module(kl)

SAMPLE = """# header, private
#
#   map | modes | mods | key | action

## Core: terminal
# private note about Return
map       | normal        | Super              | Return    | spawn foot tmux
map       | normal        | Super              | Q         | close
#> a public note
#> on two lines
map       | normal        | Super+Shift        | Q         | spawn ~/menu.sh

## Pipes
map | normal | Super | V | spawn sh -c 'cliphist list | rofi -dmenu | wl-copy'
pointer | normal | Super | BTN_LEFT | move-view

## Tags
raw | for i in $(seq 1 9)
raw | do
raw | 	riverctl map normal Super $i set-focused-tags $tags
raw | 	riverctl map normal Super+Shift $i set-view-tags $tags
raw | done
raw | all_tags=$(((1 << 32) - 1))
map | normal | Super | 0 | set-focused-tags $all_tags

## Volume (normal + locked)
map | normal,locked | None | XF86AudioMute | spawn wpctl set-mute @DEFAULT_AUDIO_SINK@ toggle

## Lid switch
#> river handles the lid
raw | for mode in normal locked; do
raw | 	riverctl map-switch $mode lid close spawn '~/lid.sh close'
raw | done

## Broken
mpa | normal | Super | X | close
map | normal | Super | Y |
"""


class Parse(unittest.TestCase):
    def setUp(self):
        self.blocks, self.errors = kl.parse(SAMPLE)
        self.by = {b["title"]: b for b in self.blocks}

    def test_headings_exact(self):
        self.assertEqual([b["title"] for b in self.blocks],
                         ["Core: terminal", "Pipes", "Tags", "Volume (normal + locked)", "Lid switch", "Broken"])
        self.assertEqual(self.by["Core: terminal"]["line"], 5)

    def test_fields_and_line(self):
        b = self.by["Core: terminal"]["binds"][0]
        self.assertEqual((b["type"], b["mode"], b["mods"], b["key"], b["action"], b["combo"]),
                         ("map", "normal", "Super", "Return", "spawn foot tmux", "Super+Return"))
        self.assertEqual(b["line"], 7)
        self.assertEqual(b["text"], SAMPLE.splitlines()[6])
        self.assertFalse(b["raw"])

    def test_comment_runs(self):
        binds = self.by["Core: terminal"]["binds"]
        # the private note covers the rows after it until the next comment run
        self.assertEqual(binds[0]["comment"], "private note about Return")
        self.assertEqual(binds[1]["comment"], "private note about Return")
        self.assertEqual(binds[2]["comment"], "a public note on two lines")
        self.assertEqual(self.by["Pipes"]["binds"][0]["comment"], "")   # blank line ends a run

    def test_pipe_in_action_stays(self):
        b = self.by["Pipes"]["binds"][0]
        self.assertEqual(b["action"], "spawn sh -c 'cliphist list | rofi -dmenu | wl-copy'")
        p = self.by["Pipes"]["binds"][1]
        self.assertEqual((p["type"], p["key"], p["combo"]), ("pointer", "BTN_LEFT", "Super+BTN_LEFT"))

    def test_raw_seq_loop(self):
        binds = self.by["Tags"]["binds"]
        self.assertEqual([b["combo"] for b in binds], ["Super+1-9", "Super+Shift+1-9", "Super+0"])
        self.assertTrue(binds[0]["raw"])
        self.assertEqual(binds[0]["action"], "set-focused-tags $tags")

    def test_modes_and_none(self):
        b = self.by["Volume (normal + locked)"]["binds"][0]
        self.assertEqual((b["mode"], b["modes"], b["combo"]), ("normal,locked", ["normal", "locked"], "XF86AudioMute"))

    def test_raw_switch_mode_loop(self):
        b = self.by["Lid switch"]["binds"][0]
        self.assertEqual((b["type"], b["mode"], b["mods"], b["key"], b["combo"]),
                         ("switch", "normal,locked", "", "lid close", "lid close"))
        self.assertEqual(b["action"], "spawn '~/lid.sh close'")
        self.assertEqual(b["comment"], "river handles the lid")

    def test_errors_reported_not_raised(self):
        self.assertEqual([(e["line"], e["message"]) for e in self.errors],
                         [(36, 'unknown type "mpa"'), (37, "missing field")])
        self.assertEqual(self.by["Broken"]["binds"], [])

    def test_unclosed_loop(self):
        _, errors = kl.parse("## T\nraw | for i in $(seq 1 3)\nraw | do\n")
        self.assertEqual(errors[-1]["message"], "a raw `for` loop has no `done`")


class Cli(unittest.TestCase):
    def run_cli(self, *args):
        r = subprocess.run([sys.executable, "-I", "-B", SCRIPT, *args], capture_output=True, text=True)
        return r.returncode, json.loads(r.stdout)

    def test_sample_file(self):
        with tempfile.NamedTemporaryFile("w", suffix=".conf", delete=False) as f:
            f.write(SAMPLE)
        self.addCleanup(os.unlink, f.name)
        code, d = self.run_cli("--conf", f.name, "--no-check")
        self.assertEqual(code, 0)
        self.assertEqual(d["file"], f.name)
        self.assertEqual(len(d["blocks"]), 6)
        self.assertEqual(d["live"]["available"], False)
        self.assertIsNone(d["live"]["initStale"])

    def test_missing_file(self):
        code, d = self.run_cli("--conf", "/nonexistent/keybindings.conf", "--no-check")
        self.assertEqual(code, 1)
        self.assertEqual(d["blocks"], [])
        self.assertTrue(d["errors"])

    def test_real_file_parses_cleanly(self):
        # the user's own keybindings.conf: no errors, and every heading found
        if not os.path.exists(kl.CONF):
            self.skipTest("no keybindings.conf")
        code, d = self.run_cli("--no-check")
        self.assertEqual(d["errors"], [])
        heads = [l[3:].strip() for l in open(kl.CONF) if l.startswith("## ")]
        self.assertEqual([b["title"] for b in d["blocks"]], heads)


if __name__ == "__main__":
    unittest.main()
