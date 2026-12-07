---
title: Bluetooth
order: 26
icon: F00AF
paths:
  scripts:
    - path: waybar/scripts/bt-menu.sh
      note: the rofi Bluetooth menu (bar click); pair = pair + trust + connect
    - waybar/scripts/bt-status.sh
    - path: quickshell/control/scripts/bluetooth-status.py
      note: BlueZ over D-Bus + pactl cards -> JSON; tests in test_bluetooth_status.py
  ui:
    - quickshell/control/sections/Bluetooth.qml
  config:
    - path: ~/.local/state/wireplumber/default-profile
      note: the profile (codec) WirePlumber saved per Bluetooth card
  system:
    - path: /usr/lib/spa-0.2/bluez5/
      note: PipeWire's bluez5 plugin (libspa-bluetooth): the A2DP and HFP profiles
    - path: /var/lib/bluetooth/
      note: pairings, root-only
  logs:
    - path: /var/log/socklog/everything/current
      note: bluetoothd
checks:
  - enabled: bluetoothd
  - proc: bluetoothd
  - pkg: bluez
  - pkg: libspa-bluetooth
---
BlueZ runs as the system service bluetoothd on the MT7921's Bluetooth half; PipeWire supplies the audio profiles. The codec is chosen in the Audio section.

## At a glance
- Controller: MT7921 combo card, Bluetooth on internal USB
- Headphones: WH-1000XM4 on SBC-XQ, multipoint on
- Saved codec: per card, by WirePlumber

## Audio profiles
- BlueZ itself only ships AVRCP; A2DP and HFP come from libspa-bluetooth (`bluez5/`)
- missing until 2026-09-02: pairing looked fine, then every connect failed with br-connection-unknown
> [!TIP]
> No "Audio Sink" UUID means a missing profile, not a pairing problem.
```sh
bluetoothctl show | grep -i uuid
```

## Pairing
- `bt-menu.sh` pairs, trusts, waits 2 s, then connects
- pair alone drops the link on purpose (Reason.Local): not a failure

## Codec
- `default-profile` keeps the choice across reconnects and reboots
> [!IMPORTANT]
> SBC-XQ over LDAC is deliberate: with multipoint on, the XM4 stops offering LDAC, and SBC-XQ beat AAC by ear.
> [!WARNING]
> Restarting WirePlumber drops Bluetooth audio for ~5 s and can bring a headset back in headset mode (HFP). Set the profile back in Audio.
