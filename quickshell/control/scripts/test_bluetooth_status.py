#!/usr/bin/env python3
"""Tests for bluetooth-status.py (the Bluetooth section's facts). Fixtures
follow this laptop's real busctl / pactl / WirePlumber output (2026-12-07),
with the addresses changed: the repo is public.

Run: python3 -I -B ~/.config/quickshell/control/scripts/test_bluetooth_status.py -v
"""
import importlib.util, json, os, sys, unittest

HERE = os.path.dirname(os.path.abspath(__file__))
sys.dont_write_bytecode = True   # no __pycache__ next to the scripts


def load(name):
    spec = importlib.util.spec_from_file_location(name.replace("-", "_"), os.path.join(HERE, name + ".py"))
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


bs = load("bluetooth-status")

V = lambda t, d: {"type": t, "data": d}
U = lambda short: f"0000{short}-0000-1000-8000-00805f9b34fb"

ADAPTER = {"org.bluez.Adapter1": {
    "Address": V("s", "02:00:00:00:00:0A"), "Name": V("s", "BlueZ 5.88"), "Alias": V("s", "akshansh-void"),
    "Powered": V("b", True), "PowerState": V("s", "on"), "Discoverable": V("b", False),
    "Pairable": V("b", False), "Discovering": V("b", False),
    "UUIDs": V("as", [U("110e"), U("111f"), U("110b"), U("110a"), U("111e"), U("1800")])}}


def device(mac, name, connected=False, paired=True, icon="audio-headset", uuids=(U("110b"),), battery=None):
    d = {"org.bluez.Device1": {
        "Address": V("s", mac), "Name": V("s", name), "Alias": V("s", name), "Icon": V("s", icon),
        "Paired": V("b", paired), "Bonded": V("b", paired), "Trusted": V("b", True), "Blocked": V("b", False),
        "Connected": V("b", connected), "UUIDs": V("as", list(uuids))}}
    if battery is not None:
        d["org.bluez.Battery1"] = {"Percentage": V("y", battery)}
    return d


OBJECTS = bs.unwrap({
    "/org/bluez": {"org.bluez.AgentManager1": {}},
    "/org/bluez/hci0": ADAPTER,
    "/org/bluez/hci0/dev_02_00_00_00_00_01": device("02:00:00:00:00:01", "Speaker", icon="audio-card"),
    "/org/bluez/hci0/dev_02_00_00_00_00_02": device("02:00:00:00:00:02", "WH-1000XM4", connected=True, battery=70),
    "/org/bluez/hci0/dev_02_00_00_00_00_03": device("02:00:00:00:00:03", "02-00-00-00-00-03", paired=False,
                                                    icon="", uuids=()),
    "/org/bluez/hci0/dev_02_00_00_00_00_04": device("02:00:00:00:00:04", "Mouse", connected=True,
                                                    icon="input-mouse", uuids=(U("1812"),)),
})

PACTL = [
    {"name": "alsa_card.pci-0000_04_00.6", "active_profile": "output:analog-stereo+input:analog-stereo",
     "properties": {"device.api": "alsa"}, "profiles": {}},
    {"name": "bluez_card.02_00_00_00_00_02", "active_profile": "a2dp-sink-sbc_xq",
     "properties": {"device.api": "bluez5", "api.bluez5.address": "02:00:00:00:00:02",
                    "device.string": "02:00:00:00:00:02"},
     "profiles": {
         "off": {"description": "Off"},
         "a2dp-sink-sbc_xq": {"description": "High Fidelity Playback (A2DP Sink, codec SBC-XQ)"},
         "headset-head-unit": {"description": "Headset Head Unit (HSP/HFP, codec mSBC)"}}},
]

DEFAULT_PROFILE = """[default-profile]
bluez_card.02_00_00_00_00_02=a2dp-sink-sbc_xq
bluez_card.02_00_00_00_00_01=a2dp-sink
"""


class Controller(unittest.TestCase):
    def test_controller(self):
        c = bs.bluez(OBJECTS)["controller"]
        self.assertEqual((c["address"], c["alias"], c["powered"]), ("02:00:00:00:00:0A", "akshansh-void", True))
        self.assertFalse(c["discoverable"])
        self.assertEqual(c["audioProfiles"], ["Audio Source", "Audio Sink", "Handsfree", "Handsfree Audio Gateway"])

    def test_no_audio_profiles_without_libspa_bluetooth(self):
        # 2026-09-02: only AVRCP registered -> every connect failed
        objs = json.loads(json.dumps(OBJECTS))
        objs["/org/bluez/hci0"]["org.bluez.Adapter1"]["UUIDs"] = [U("110e"), U("110c")]
        self.assertEqual(bs.bluez(objs)["controller"]["audioProfiles"], [])

    def test_no_bluez(self):
        self.assertEqual(bs.bluez({}), {"controller": None, "devices": []})


class Devices(unittest.TestCase):
    def setUp(self):
        self.d = bs.bluez(OBJECTS)["devices"]

    def test_connected_first_then_by_name(self):
        self.assertEqual([x["name"] for x in self.d], ["Mouse", "WH-1000XM4", "", "Speaker"])

    def test_dashed_mac_name_is_no_name(self):
        unnamed = next(x for x in self.d if x["address"].endswith("03"))
        self.assertEqual(unnamed["name"], "")
        self.assertFalse(unnamed["paired"])
        self.assertFalse(unnamed["audio"])

    def test_battery_only_when_exposed(self):
        by = {x["name"]: x for x in self.d}
        self.assertEqual(by["WH-1000XM4"]["battery"], 70)
        self.assertIsNone(by["Speaker"]["battery"])

    def test_audio_flag(self):
        by = {x["name"]: x["audio"] for x in self.d}
        self.assertEqual(by, {"Mouse": False, "WH-1000XM4": True, "": False, "Speaker": True})


class PipeWire(unittest.TestCase):
    def test_bluez_cards_only_with_codec(self):
        c = bs.cards(PACTL)
        self.assertEqual(list(c), ["02:00:00:00:00:02"])
        self.assertEqual(c["02:00:00:00:00:02"]["profile"], "a2dp-sink-sbc_xq")
        self.assertEqual(c["02:00:00:00:00:02"]["codec"], "SBC-XQ")

    def test_headset_mode_codec(self):
        p = json.loads(json.dumps(PACTL))
        p[1]["active_profile"] = "headset-head-unit"
        self.assertEqual(bs.cards(p)["02:00:00:00:00:02"]["codec"], "mSBC")

    def test_mac_from_card_name_when_props_missing(self):
        p = [{"name": "bluez_card.02_00_00_00_00_09", "active_profile": "off", "properties": {}, "profiles": {}}]
        self.assertIn("02:00:00:00:00:09", bs.cards(p))

    def test_saved_profiles(self):
        s = bs.saved_profiles(DEFAULT_PROFILE)
        self.assertEqual(s, {"02:00:00:00:00:02": "a2dp-sink-sbc_xq", "02:00:00:00:00:01": "a2dp-sink"})
        self.assertEqual(bs.saved_profiles(None), {})


class Main(unittest.TestCase):
    def test_runs_and_prints_json(self):
        # Against the real machine: whatever is missing must become notes.
        d = bs.collect()
        for k in ("controller", "devices", "notes", "pipewire"):
            self.assertIn(k, d)
        json.dumps(d)


if __name__ == "__main__":
    unittest.main()
