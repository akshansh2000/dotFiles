#!/usr/bin/env python3
"""Control centre, Keybindings section: river/keybindings.conf as JSON (2026-12-07).

Read-only. keybindings.conf is the source of truth; gen-keybindings.sh renders
it into the generated block of river/init and `--apply` replays that live.
This reads the same rows the same way (pipe fields, trimmed; a `|` inside the
action stays in the action), so what is listed is what gen-keybindings emits.

Output - the shape is STABLE (the `/` search reuses it; add fields, don't
rename or remove them):

  {
    "file":   "/home/.../river/keybindings.conf",
    "blocks": [                       # one per `## ` heading, in file order
      {
        "title": "Session / lock",    # the heading text exactly, without "## "
                                      # ("" for rows before the first heading)
        "line":  171,                 # 1-based line of the heading
        "binds": [
          {
            "type":    "map",         # map | pointer | switch
            "mode":    "normal,locked",   # the modes as written, comma-joined
            "modes":   ["normal", "locked"],
            "mods":    "Super+Control",   # as written ("None" = no modifier;
                                      #   "" for a switch)
            "key":     "Q",           # keysym / button / "lid close"; a raw
                                      #   loop over $(seq 1 9) gives "1-9"
            "combo":   "Super+Control+Q", # mods+key, "None+" dropped
            "action":  "spawn ~/.config/waylock/lock.sh",   # unquoted, as written
            "comment": "Super+Control+Q mirrors macOS's ...",  # the comment
                                      #   lines (#> and #) right above this row's
                                      #   run of rows, joined; "" if none
            "line":    176,           # 1-based line in keybindings.conf
            "text":    "map | normal | Super+Control | Q | spawn ...",  # exact line
            "raw":     false          # true = found in `raw |` shell lines
          }
        ]
      }
    ],
    "errors": [{"line": 12, "text": "...", "message": "unknown type \\"mpa\\""}],
    "live": {
      "available": false,             # riverctl can't list bindings (river 0.3.x
      "why": "...",                   #   has map/unmap only), so "live" is the
      "initStale": false,             #   next best thing: is init's generated
      "check": "~/.config/river/gen-keybindings.sh --check"   # block current?
    }                                 # initStale: true/false, null = unknown
  }

A comment run (consecutive `#`/`#>` lines, not `##`) belongs to the rows that
follow it until a blank line, the next comment run or heading: the way the
file reads. Raw lines are shell; only `riverctl map|map-pointer|map-switch`
calls in them are listed, and a `for VAR in WORDS` / `for VAR in $(seq A B)`
loop around them is expanded symbolically ($mode -> its words as modes, a
seq variable in the key -> "A-B"), never executed.

  python3 -I keybindings-list.py [--conf F] [--no-check]
"""
import argparse, json, os, re, subprocess, sys

sys.dont_write_bytecode = True

HOME = os.path.expanduser("~")
CONF = os.path.join(HOME, ".config/river/keybindings.conf")
GEN = os.path.join(HOME, ".config/river/gen-keybindings.sh")

_RIVERCTL = re.compile(r"^\s*riverctl\s+(map|map-pointer|map-switch)\s+(\S+)\s+(\S+)\s+(\S+)\s+(.*?)\s*$")
_FOR = re.compile(r"^\s*for\s+(\w+)\s+in\s+(.*?)\s*(;\s*do)?\s*$")
_SEQ = re.compile(r"^\$\(\s*seq\s+(\d+)\s+(\d+)\s*\)$")


def fields(rest):
    """Split one pipe-delimited field off the front, like gen-keybindings'
    awk field(): only the first n-1 pipes split, the action keeps the rest."""
    p = rest.find("|")
    if p < 0:
        return rest.strip(), ""
    return rest[:p].strip(), rest[p + 1:]


def combo(mods, key):
    if not mods or mods == "None":
        return key
    return mods + "+" + key


def bind(type_, modes, mods, key, action, comment, line, text, raw):
    return {"type": type_, "mode": ",".join(modes), "modes": modes, "mods": mods, "key": key,
            "combo": combo(mods, key), "action": action, "comment": comment,
            "line": line, "text": text, "raw": raw}


def expand_raw(cmd, loop):
    """A raw `riverctl map...` line -> (type, modes, mods, key, action) with the
    loop variable substituted symbolically, or None if it isn't a binding."""
    m = _RIVERCTL.match(cmd)
    if not m:
        return None
    verb, mode, a, b, action = m.groups()
    if verb == "map-switch":     # map-switch MODE SWITCH STATE ACTION
        type_, mods, key = "switch", "", a + " " + b
    else:
        type_, mods, key = ("pointer" if verb == "map-pointer" else "map"), a, b
    modes = [mode]
    if loop:
        var, words, seq = loop
        ref = "$" + var
        if mode in (ref, "${%s}" % var):
            modes = list(words)
        if seq and key in (ref, "${%s}" % var):
            key = f"{seq[0]}-{seq[1]}"
    return type_, modes, mods, key, action


def parse(text):
    blocks, errors = [], []
    cur = {"title": "", "line": 0, "binds": []}
    comment, after_rows = "", False       # the current comment run; rows have taken it
    loop, loop_pending = None, None       # (var, words, seq) while inside for ... done
    for n, line in enumerate(text.splitlines(), 1):
        s = line.strip()
        if s == "":
            comment, after_rows = "", False
            continue
        if s.startswith("##"):
            if cur["binds"] or cur["title"]:
                blocks.append(cur)
            cur = {"title": s[2:].strip(), "line": n, "binds": []}
            comment, after_rows = "", False
            continue
        if s.startswith("#"):
            if after_rows:        # a comment after rows starts a new run
                comment, after_rows = "", False
            note = s[2:].strip() if s.startswith("#>") else s[1:].strip()
            if note:
                comment = (comment + " " + note).strip()
            continue
        after_rows = True
        type_, rest = fields(line)
        if type_ == "raw":
            cmd = rest[1:] if rest.startswith(" ") else rest
            c = cmd.strip()
            m = _FOR.match(c)
            if m:
                words_s = m.group(2)
                sm = _SEQ.match(words_s)
                seq = (int(sm.group(1)), int(sm.group(2))) if sm else None
                words = [] if sm else words_s.split()
                loop_pending = (m.group(1), words, seq)
                if m.group(3):
                    loop, loop_pending = loop_pending, None
            elif c == "do" and loop_pending:
                loop, loop_pending = loop_pending, None
            elif c == "done" or c.startswith("done;") or c.startswith("done "):
                loop = None
            else:
                got = expand_raw(c, loop)
                if got:
                    cur["binds"].append(bind(*got, comment, n, line, True))
            continue
        if type_ not in ("map", "pointer"):
            errors.append({"line": n, "text": line, "message": f'unknown type "{type_}"'})
            continue
        modes, rest = fields(rest)
        mods, rest = fields(rest)
        key, rest = fields(rest)
        action = rest.strip()
        if not (modes and mods and key and action):
            errors.append({"line": n, "text": line, "message": "missing field"})
            continue
        cur["binds"].append(bind(type_, [m.strip() for m in modes.split(",") if m.strip()],
                                 mods, key, action, comment, n, line, False))
    if cur["binds"] or cur["title"]:
        blocks.append(cur)
    if loop or loop_pending:
        errors.append({"line": 0, "text": "", "message": "a raw `for` loop has no `done`"})
    return blocks, errors


def init_stale(gen):
    """gen-keybindings.sh --check: exit 0 = init's block matches, 1 = stale.
    It only renders and compares (in a temp dir); init isn't touched."""
    try:
        r = subprocess.run([gen, "--check"], capture_output=True, text=True, timeout=5)
    except (OSError, subprocess.TimeoutExpired):
        return None
    return {0: False, 1: True}.get(r.returncode)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--conf", default=CONF)
    ap.add_argument("--no-check", action="store_true", help="skip gen-keybindings.sh --check")
    a = ap.parse_args()
    try:
        with open(a.conf, errors="replace") as f:
            text = f.read()
    except OSError as e:
        json.dump({"file": a.conf, "blocks": [], "errors": [{"line": 0, "text": "", "message": str(e)}],
                   "live": {"available": False, "why": "", "initStale": None, "check": ""}}, sys.stdout)
        print()
        return 1
    blocks, errors = parse(text)
    gen_tilde = "~" + GEN[len(HOME):] if GEN.startswith(HOME) else GEN
    out = {
        "file": a.conf,
        "blocks": blocks,
        "errors": errors,
        "live": {
            "available": False,
            "why": "riverctl (river 0.3) can map and unmap but has no command that lists bindings",
            "initStale": None if a.no_check else init_stale(GEN),
            "check": gen_tilde + " --check",
        },
    }
    json.dump(out, sys.stdout)
    print()
    return 0


if __name__ == "__main__":
    sys.exit(main())
