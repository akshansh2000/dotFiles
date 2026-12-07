#!/usr/bin/env python3
"""Control centre, Idle, lock & lid: "keep awake" (2026-12-07).

  python3 -I idle-lock-keep-awake.py on     hold an inhibit until `off`
  python3 -I idle-lock-keep-awake.py off    release it
  python3 -I idle-lock-keep-awake.py status prints the holder's pid, or 0

No new mechanism: it asks the same org.freedesktop.ScreenSaver.Inhibit that
Firefox uses, which river/screensaver-inhibit.py answers by stopping the idle
ladder (sv/swayidle) and refcounting holders - so this and a playing video
compose, and the ladder comes back when the LAST one lets go. Stopping
sv/swayidle by hand would not: the next video's release would restart it.

A cookie lives only as long as the D-Bus connection that took it (the service
watches NameOwnerChanged), so `on` forks a small holder that keeps its
connection open, and `off` ends it. A crash, a logout (the bus goes) or
`kill` releases it the same way. The parent waits for the holder's answer, so
`on` exits 0 only once the inhibit is really held, else 1 with the reason.

What it pauses is the whole ladder, the 30-minute lock included; the
before-sleep lock (sv/swayidle-sleep) is untouched, and closing the lid on
battery still suspends. Uses pygobject (Gio), not stdlib only: the one way to
hold a bus connection from Python here, and screensaver-inhibit.py's own
dependency.

The holder's pid is in $XDG_RUNTIME_DIR/control-keep-awake.pid.
"""
import os, signal, sys

sys.dont_write_bytecode = True

BUS_NAME = "org.freedesktop.ScreenSaver"
PATH = "/org/freedesktop/ScreenSaver"
APP, REASON = "Control centre", "Keep awake"
RUN_DIR = os.environ.get("XDG_RUNTIME_DIR") or "/tmp"
PIDFILE = os.path.join(RUN_DIR, "control-keep-awake.pid")


def holder_pid():
    """The live holder's pid, or 0 (a stale file's pid may be reused)."""
    try:
        with open(PIDFILE) as f:
            pid = int(f.read().strip() or 0)
        with open(f"/proc/{pid}/cmdline", "rb") as f:
            cmd = f.read().replace(b"\0", b" ").decode(errors="replace")
    except (OSError, ValueError):
        return 0
    return pid if pid > 0 and os.path.basename(__file__) in cmd else 0


def hold(report_fd):
    """In the holder: take the inhibit, report on report_fd, wait for SIGTERM."""
    import gi
    gi.require_version("Gio", "2.0")
    from gi.repository import Gio, GLib

    def report(msg):
        os.write(report_fd, msg.encode())
        os.close(report_fd)

    try:
        bus = Gio.bus_get_sync(Gio.BusType.SESSION, None)
        res = bus.call_sync(BUS_NAME, PATH, BUS_NAME, "Inhibit", GLib.Variant("(ss)", (APP, REASON)),
                            GLib.VariantType("(u)"), Gio.DBusCallFlags.NONE, 5000, None)
    except Exception as e:   # noqa: BLE001 - any failure is reported, not raised
        msg = str(e)
        if "ServiceUnknown" in msg or "was not provided" in msg:
            msg = "nothing owns org.freedesktop.ScreenSaver: is sv/screensaver-inhibit running?"
        report("error: " + msg)
        return 1
    (cookie,) = res.unpack()
    with open(PIDFILE, "w") as f:
        f.write(f"{os.getpid()}\n")
    loop = GLib.MainLoop()

    def stop(*_):
        try:   # a polite release; closing the connection would do it anyway
            bus.call_sync(BUS_NAME, PATH, BUS_NAME, "UnInhibit", GLib.Variant("(u)", (cookie,)),
                          None, Gio.DBusCallFlags.NONE, 2000, None)
        except Exception:   # noqa: BLE001
            pass
        loop.quit()
        return GLib.SOURCE_REMOVE

    GLib.unix_signal_add(GLib.PRIORITY_DEFAULT, signal.SIGTERM, stop)
    GLib.unix_signal_add(GLib.PRIORITY_DEFAULT, signal.SIGINT, stop)
    report(f"ok {cookie}")
    loop.run()   # the shared session bus exits the process if the bus goes away
    try:
        if holder_pid() == os.getpid():
            os.unlink(PIDFILE)
    except OSError:
        pass
    return 0


def on():
    if holder_pid():
        print("already on")
        return 0
    r, w = os.pipe()
    pid = os.fork()
    if pid == 0:   # the holder: its own session, so closing the caller can't take it down
        os.close(r)
        os.setsid()
        devnull = os.open(os.devnull, os.O_RDWR)
        for fd in (0, 1, 2):
            os.dup2(devnull, fd)
        os._exit(hold(w))
    os.close(w)
    answer = b""
    while True:
        chunk = os.read(r, 4096)
        if not chunk:
            break
        answer += chunk
    os.close(r)
    answer = answer.decode(errors="replace").strip()
    if answer.startswith("ok"):
        print(f"on: holding inhibit cookie {answer.split()[-1]} (pid {holder_pid() or pid})")
        return 0
    print(answer or "error: the holder exited without an answer", file=sys.stderr)
    return 1


def off():
    pid = holder_pid()
    if not pid:
        print("already off")
        return 0
    os.kill(pid, signal.SIGTERM)
    print(f"off: stopped pid {pid}")
    return 0


def main():
    cmd = sys.argv[1] if len(sys.argv) > 1 else ""
    if cmd == "on":
        return on()
    if cmd == "off":
        return off()
    if cmd == "status":
        print(holder_pid())
        return 0
    print("usage: idle-lock-keep-awake.py on|off|status", file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main())
