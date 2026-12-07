---
title: Network
order: 25
icon: F05A9
paths:
  config:
    - path: system/etc/iwd/main.conf
      note: Country=IN and iwd's own DHCP (staged; install.sh puts it in /etc)
    - path: /etc/resolvconf.conf
      note: name_servers_append + deny_interfaces; only in /etc (user's call, 2026-11-25)
    - path: /etc/sv/tailscaled/conf
      note: --no-logs-no-support; only in /etc
  scripts:
    - path: waybar/scripts/wifi-menu.sh
      note: the rofi Wi-Fi menu (bar click); passphrases go in here
    - waybar/scripts/wifi-status.sh
    - waybar/scripts/iwctl-lib.sh
    - path: quickshell/control/scripts/network-status.py
      note: iwd over D-Bus, ip, resolv.conf, tailscale -> JSON; tests in test_network_status.py
  ui:
    - quickshell/control/sections/Network.qml
  system:
    - path: /var/lib/iwd/
      note: known networks, root-only (iwctl asks iwd over D-Bus instead)
    - /etc/resolv.conf
    - /lib/firmware/regulatory.db
    - path: /var/lib/tailscale/
      note: tailscaled.state, root-only
  logs:
    - path: /var/log/socklog/everything/current
      note: "iwd's state changes: grep 'iwd: event: state'"
checks:
  - enabled: iwd
  - proc: iwd
  - enabled: tailscaled
  - proc: tailscaled
  - pkg: wireless-regdb
---
iwd is the only network daemon and does its own DHCP. DNS goes through openresolv with Tailscale's MagicDNS first; Tailscale is a system service.

## At a glance
- Card: MediaTek MT7921 (mt7921e), wlp2s0
- Daemon: iwd, EnableNetworkConfiguration=true
- Country: IN (needs wireless-regdb)
- DNS: 100.100.100.100, then 1.1.1.1 / 8.8.8.8
- Tailscale: /var/service/tailscaled, operator akshansh

## Wi-Fi
- iwctl works without sudo: iwd's D-Bus policy lets group wheel in
- disconnect is station-wide and stops autoconnect until the next explicit connect
- a known network connects without a passphrase
> [!CAUTION]
> dhcpcd and wpa_supplicant are installed but must stay disabled: they would fight iwd.

## Regulatory domain
- `main.conf`'s Country=IN does nothing without `regulatory.db`
- without it: country 00, 5 GHz passive-scan only, ~17 s to connect after boot (now ~1 s)
- after installing wireless-regdb: reboot (cfg80211 reads it once)
> [!IMPORTANT]
> Slow connects were discovery, not association. Check `iw reg get` before touching iwd.

## DNS and Tailscale
- `resolvconf.conf`: name_servers_append, and deny_interfaces="wlp2s0*" keeps the router's DNS out
- glibc reads only the first 3 nameservers
- Mac mini files: sftp in pcmanfm; the Mac mounts the laptop with sshfs over Tailscale SSH
> [!WARNING]
> name_servers= is prepended: 1.1.1.1's NXDOMAIN for *.ts.net won and MagicDNS broke.
```sh
sudo resolvconf -u
```
