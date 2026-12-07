#!/usr/bin/env python3
"""Control centre, Bluetooth section: the controller, the devices BlueZ
knows and, for a connected audio device, its PipeWire profile - as JSON
(2026-12-07).

Read-only and no root. Sources, each optional (a failure becomes a line in
"notes", never a crash):
  BlueZ      over D-Bus with `busctl --json` (GetManagedObjects): Adapter1,
             Device1 and Battery1 (BlueZ only exposes a battery while the
             device is connected and reports one). bluez.conf lets anyone
             talk to org.bluez. The adapter's UUIDs say whether A2DP/HFP are
             registered: those come from PipeWire's bluez5 plugin
             (libspa-bluetooth), and without them every connect fails with
             br-connection-unknown (2026-09-02).
  PipeWire   `pactl --format=json list cards` for each bluez_card's active
             profile (the codec), and WirePlumber's saved choice from
             ~/.local/state/wireplumber/default-profile.
Tests: python3 -I -B test_bluetooth_status.py (in this folder).

  usage: python3 -I bluetooth-status.py
"""
import json, os, re, shutil, subprocess, sys, time

BLUEZ = "org.bluez"
DEFAULT_PROFILE = os.path.expanduser("~/.local/state/wireplumber/default-profile")
# Profile UUIDs that matter for audio, by their 16-bit short form.
AUDIO_UUIDS = {"110a": "Audio Source", "110b": "Audio Sink",
               "111e": "Handsfree", "111f": "Handsfree Audio Gateway"}


def run(cmd, timeout=10):
    """(stdout, stderr, code); code None when the tool isn't installed."""
    if not shutil.which(cmd[0]):
        return "", f"{cmd[0]}: not installed", None
    try:
        p = subprocess.run(cmd, capture_output=True, text=True, timeout=timeout)
    except (OSError, subprocess.TimeoutExpired) as e:
        return "", str(e), 1
    return p.stdout, p.stderr, p.returncode


def read(path):
    try:
        with open(path) as f:
            return f.read()
    except OSError:
        return None


def unwrap(v):
    """busctl --json wraps every variant as {"type", "data"}: strip it."""
    if isinstance(v, dict):
        if set(v) == {"type", "data"}:
            return unwrap(v["data"])
        return {k: unwrap(x) for k, x in v.items()}
    if isinstance(v, list):
        return [unwrap(x) for x in v]
    return v


def short_uuid(u):
    """'0000110b-0000-1000-8000-00805f9b34fb' -> '110b' (Bluetooth base UUID)."""
    u = (u or "").lower()
    if u.endswith("-0000-1000-8000-00805f9b34fb") and u.startswith("0000"):
        return u[4:8]
    return u


def mac_key(mac):
    return (mac or "").upper().replace("_", ":")


# ---- BlueZ ----
def bluez(objects):
    """GetManagedObjects -> {controller, devices}. One controller (hci0 here);
    devices sorted connected first, then by name."""
    ctrl = None
    devices = []
    for path in sorted(objects):
        ifaces = objects[path]
        a = ifaces.get(BLUEZ + ".Adapter1")
        if a and ctrl is None:
            uu = {short_uuid(u) for u in a.get("UUIDs") or []}
            ctrl = {"path": path, "address": a.get("Address", ""), "name": a.get("Name", ""),
                    "alias": a.get("Alias", ""), "powered": bool(a.get("Powered")),
                    "powerState": a.get("PowerState", ""),
                    "discoverable": bool(a.get("Discoverable")), "pairable": bool(a.get("Pairable")),
                    "discovering": bool(a.get("Discovering")),
                    "audioProfiles": [AUDIO_UUIDS[k] for k in sorted(AUDIO_UUIDS) if k in uu]}
        d = ifaces.get(BLUEZ + ".Device1")
        if d:
            mac = d.get("Address", "")
            name = d.get("Alias") or d.get("Name") or ""
            # bluez uses the dashed MAC as the name until it learns a real one
            if name.replace("-", ":").upper() == mac.upper():
                name = ""
            bat = ifaces.get(BLUEZ + ".Battery1")
            devices.append({
                "path": path, "address": mac, "name": name, "icon": d.get("Icon", ""),
                "paired": bool(d.get("Paired")), "bonded": bool(d.get("Bonded")),
                "trusted": bool(d.get("Trusted")), "blocked": bool(d.get("Blocked")),
                "connected": bool(d.get("Connected")),
                "battery": bat.get("Percentage") if bat else None,
                "audio": any(short_uuid(u) in AUDIO_UUIDS for u in d.get("UUIDs") or [])
                         or (d.get("Icon", "").startswith("audio")),
            })
    devices.sort(key=lambda x: (not x["connected"], (x["name"] or x["address"]).lower()))
    return {"controller": ctrl, "devices": devices}


# ---- PipeWire ----
def cards(pactl_json):
    """pactl --format=json list cards -> {MAC: {card, profile, description}}
    for bluez cards only."""
    out = {}
    for c in pactl_json or []:
        name = c.get("name", "")
        if not name.startswith("bluez_card."):
            continue
        props = c.get("properties") or {}
        mac = mac_key(props.get("api.bluez5.address") or props.get("device.string") or name[len("bluez_card."):])
        active = c.get("active_profile", "")
        desc = ((c.get("profiles") or {}).get(active) or {}).get("description", "")
        m = re.search(r"codec ([^)]+)\)", desc)
        out[mac] = {"card": name, "profile": active, "description": desc,
                    "codec": m.group(1) if m else ""}
    return out


def saved_profiles(text):
    """WirePlumber's default-profile: 'bluez_card.F8_4E_..=a2dp-sink-sbc_xq'."""
    out = {}
    for line in (text or "").splitlines():
        m = re.match(r"\s*bluez_card\.([0-9A-Fa-f_]+)\s*=\s*(\S+)", line)
        if m:
            out[mac_key(m.group(1))] = m.group(2)
    return out


def collect():
    notes = []
    out = {"notes": notes, "generated": time.strftime("%H:%M:%S")}
    o, err, code = run(["busctl", "--system", "--json=short", "call", BLUEZ, "/",
                        "org.freedesktop.DBus.ObjectManager", "GetManagedObjects"])
    objects = {}
    if code is None:
        notes.append("busctl isn't installed (elogind provides it)")
    elif code != 0:
        notes.append("BlueZ over D-Bus: " + ((err.strip().splitlines() or ["is bluetoothd running?"])[-1]))
    else:
        try:
            data = json.loads(o).get("data", [])
            objects = unwrap(data[0]) if data else {}
        except ValueError:
            notes.append("busctl gave no usable output")
    out.update(bluez(objects))

    p, err, code = run(["pactl", "--format=json", "list", "cards"])
    out["pipewire"] = code == 0
    try:
        live = cards(json.loads(p)) if code == 0 else {}
    except ValueError:
        live = {}
    if code is not None and code != 0:
        notes.append("pactl can't reach pipewire-pulse: codec unknown")
    saved = saved_profiles(read(DEFAULT_PROFILE))
    for d in out["devices"]:
        k = mac_key(d["address"])
        d["card"] = live.get(k)
        d["savedProfile"] = saved.get(k, "")
    return out


def main(argv):
    json.dump(collect(), sys.stdout)
    sys.stdout.write("\n")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
