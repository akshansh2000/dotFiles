#!/usr/bin/env python3
"""Control centre, Network section: Wi-Fi, DNS, Tailscale and the regulatory
domain as JSON (2026-12-07).

Read-only and no root. Sources, each optional (a missing tool or a refused
read becomes a line in "notes", never a crash):
  iwd        over D-Bus with `busctl --json` (GetManagedObjects, the station's
             GetOrderedNetworks and GetDiagnostics), not by parsing iwctl's
             coloured tables. iwd's D-Bus policy lets group wheel talk to it,
             so this works as the user; the known networks come from the same
             objects (/var/lib/iwd itself is root-only).
  ip         `ip -j addr` / `ip -j route` for the addresses and the gateway.
  DNS        /etc/resolv.conf as written, `resolvconf -l` for what each
             source offered, /etc/resolvconf.conf for the append list and the
             denied interfaces - so every nameserver gets an origin.
  Tailscale  `tailscale status --json` (operator=akshansh, so no sudo).
  regdb      `iw reg get` + /lib/firmware/regulatory.db + iwd's Country=.

--scan first asks iwd for a fresh scan (`iwctl station DEV scan`, what the
rofi menu's "rescan" does) and waits up to 10 s for it to finish.
Tests: python3 -I -B test_network_status.py (in this folder).

  usage: python3 -I network-status.py [--scan]
"""
import fnmatch, json, os, re, shutil, subprocess, sys, time

IWD = "net.connman.iwd"
RESOLV = "/etc/resolv.conf"
RESOLVCONF_CONF = "/etc/resolvconf.conf"
IWD_CONF = "/etc/iwd/main.conf"
REGDB = "/lib/firmware/regulatory.db"
TAILSCALE_DNS = {"100.100.100.100", "fd7a:115c:a1e0::53"}
GLIBC_MAXNS = 3       # glibc reads only the first 3 nameservers (resolv.h MAXNS)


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


# ---- D-Bus through busctl ----
def unwrap(v):
    """busctl --json wraps every variant as {"type", "data"}: strip that,
    recursively, so properties read as plain values."""
    if isinstance(v, dict):
        if set(v) == {"type", "data"}:
            return unwrap(v["data"])
        return {k: unwrap(x) for k, x in v.items()}
    if isinstance(v, list):
        return [unwrap(x) for x in v]
    return v


def busctl_call(dest, path, iface, method):
    out, err, code = run(["busctl", "--system", "--json=short", "call", dest, path, iface, method])
    if code != 0:
        raise RuntimeError((err.strip() or f"busctl exit {code}").splitlines()[-1])
    data = json.loads(out).get("data", [])
    return unwrap(data[0]) if data else None


# ---- Wi-Fi (iwd) ----
def band(freq):
    if not freq:
        return ""
    if 2400 <= freq < 2500:
        return "2.4 GHz"
    if 5150 <= freq < 5925:
        return "5 GHz"
    if 5925 <= freq <= 7125:
        return "6 GHz"
    return ""


def find_station(objects):
    """The first iwd device in station mode: (path, Device props, Station props)."""
    for path in sorted(objects):
        ifaces = objects[path]
        if IWD + ".Device" in ifaces:
            dev = ifaces[IWD + ".Device"]
            return path, dev, ifaces.get(IWD + ".Station")
    return None, None, None


def wifi(objects, ordered, diag):
    """iwd's objects (+ GetOrderedNetworks [[path, 100*dBm]], GetDiagnostics)
    -> the link, the visible networks (strongest first) and the known ones."""
    path, dev, st = find_station(objects)
    known = []
    for p, ifaces in objects.items():
        k = ifaces.get(IWD + ".KnownNetwork")
        if k:
            known.append({"name": k.get("Name", ""), "type": k.get("Type", ""),
                          "hidden": bool(k.get("Hidden")), "autoconnect": bool(k.get("AutoConnect", True)),
                          "last": k.get("LastConnectedTime", ""), "path": p})
    known.sort(key=lambda k: k["last"], reverse=True)
    if not dev:
        return {"device": None, "known": known, "networks": []}

    adapter = objects.get(dev.get("Adapter", ""), {}).get(IWD + ".Adapter", {})
    connected_path = (st or {}).get("ConnectedNetwork", "")
    nets = []
    for npath, signal in ordered or []:
        n = objects.get(npath, {}).get(IWD + ".Network")
        if not n:
            continue
        nets.append({"name": n.get("Name", ""), "type": n.get("Type", ""),
                     "dbm": round(signal / 100) if isinstance(signal, (int, float)) else None,
                     "known": bool(n.get("KnownNetwork")),
                     "connected": npath == connected_path})
    cn = objects.get(connected_path, {}).get(IWD + ".Network", {}) if connected_path else {}
    link = None
    if cn:
        d = diag or {}
        link = {
            "ssid": cn.get("Name", ""),
            "type": cn.get("Type", ""),
            "frequency": d.get("Frequency"),
            "band": band(d.get("Frequency")),
            "channel": d.get("Channel"),
            "security": d.get("Security", ""),
            "rssi": d.get("RSSI"),
            "avgRssi": d.get("AverageRSSI"),
            "mode": d.get("RxMode", ""),
            # iwd reports bitrates in units of 100 kbit/s
            "txMbit": round(d["TxBitrate"] / 10) if d.get("TxBitrate") else None,
            "rxMbit": round(d["RxBitrate"] / 10) if d.get("RxBitrate") else None,
            "bss": d.get("ConnectedBss", ""),
            "seconds": d.get("ConnectedTime"),
        }
    return {
        "device": {"name": dev.get("Name", ""), "address": dev.get("Address", ""),
                   "powered": bool(dev.get("Powered")), "mode": dev.get("Mode", ""),
                   "path": path, "model": adapter.get("Model", ""), "vendor": adapter.get("Vendor", "")},
        "state": (st or {}).get("State", "off" if not dev.get("Powered") else ""),
        "scanning": bool((st or {}).get("Scanning")),
        "link": link,
        "networks": nets,
        "known": known,
    }


# ---- addresses ----
def addresses(addr_json, route_json, iface):
    """ip -j addr / ip -j route default -> global IPv4/IPv6 and the gateway."""
    v4, v6, gw = [], [], ""
    for link in addr_json or []:
        if link.get("ifname") != iface:
            continue
        for a in link.get("addr_info", []):
            if a.get("scope") != "global":
                continue
            s = f"{a.get('local')}/{a.get('prefixlen')}"
            (v4 if a.get("family") == "inet" else v6).append(s)
    for r in route_json or []:
        if r.get("dev") == iface and r.get("gateway"):
            gw = r["gateway"]
            break
    return {"ipv4": v4, "ipv6": v6, "gateway": gw}


# ---- DNS ----
def parse_resolv(text):
    servers, search = [], []
    for line in (text or "").splitlines():
        parts = line.split("#", 1)[0].split()
        if len(parts) >= 2 and parts[0] == "nameserver":
            servers.append(parts[1])
        elif parts and parts[0] in ("search", "domain"):
            search = parts[1:]
    return servers, search


def parse_resolvconf_l(text):
    """`resolvconf -l`: one block per source, each starting with
    '# resolv.conf from NAME'."""
    blocks, cur = [], None
    for line in (text or "").splitlines():
        m = re.match(r"#\s*resolv\.conf from (\S+)", line)
        if m:
            cur = {"name": m.group(1), "nameservers": [], "search": []}
            blocks.append(cur)
            continue
        if cur is None:
            continue
        servers, search = parse_resolv(line)
        for s in servers:
            if s not in cur["nameservers"]:
                cur["nameservers"].append(s)
        if search:
            cur["search"] = search
    return blocks


def parse_shell_vars(text):
    """KEY="value" lines of a shell-style config (resolvconf.conf), comments
    and unquoted values included. No expansion: enough for this file."""
    out = {}
    for line in (text or "").splitlines():
        m = re.match(r'\s*([A-Za-z_][A-Za-z0-9_]*)=("([^"]*)"|\'([^\']*)\'|(\S*))', line)
        if m:
            out[m.group(1)] = next(g for g in (m.group(3), m.group(4), m.group(5)) if g is not None)
    return out


def dns(resolv_text, sources, conf):
    servers, search = parse_resolv(resolv_text)
    append = conf.get("name_servers_append", "").split()
    prepend = conf.get("name_servers", "").split()
    deny = conf.get("deny_interfaces", "").split()
    for s in sources:
        s["denied"] = any(fnmatch.fnmatch(s["name"], pat) for pat in deny)
        s["denyRule"] = next((pat for pat in deny if fnmatch.fnmatch(s["name"], pat)), "")
    rows = []
    for i, addr in enumerate(servers):
        src = next((s["name"] for s in sources if not s["denied"] and addr in s["nameservers"]), "")
        if src == "tailscale" or (not src and addr in TAILSCALE_DNS):
            origin = "Tailscale MagicDNS"
        elif src:
            origin = src
        elif addr in append:
            origin = "resolvconf.conf name_servers_append"
        elif addr in prepend:
            origin = "resolvconf.conf name_servers"
        else:
            origin = "unknown"
        rows.append({"addr": addr, "origin": origin, "used": i < GLIBC_MAXNS})
    return {"servers": rows, "search": search, "sources": sources,
            "append": append, "prepend": prepend, "deny": deny}


# ---- Tailscale ----
def short_dns(name):
    return (name or "").rstrip(".").split(".")[0]


def tailscale(st):
    """`tailscale status --json` -> self, peers (online first) and exit node."""
    if not st:
        return None
    me = st.get("Self") or {}
    peers = []
    for p in (st.get("Peer") or {}).values():
        ips = p.get("TailscaleIPs") or []
        conn = ""
        if p.get("Online"):
            conn = ("direct " + p["CurAddr"]) if p.get("CurAddr") else \
                   (("relay " + p["Relay"]) if p.get("Active") and p.get("Relay") else "idle")
        peers.append({"name": short_dns(p.get("DNSName")) or p.get("HostName", ""),
                      "host": p.get("HostName", ""), "os": p.get("OS", ""),
                      "ip": next((i for i in ips if ":" not in i), ips[0] if ips else ""),
                      "online": bool(p.get("Online")), "active": bool(p.get("Active")),
                      "connection": conn, "lastSeen": p.get("LastSeen", ""),
                      "exitNode": bool(p.get("ExitNode")), "exitNodeOption": bool(p.get("ExitNodeOption"))})
    peers.sort(key=lambda p: (not p["online"], p["name"].lower()))
    tailnet = st.get("CurrentTailnet") or {}
    ips = me.get("TailscaleIPs") or st.get("TailscaleIPs") or []
    return {
        "state": st.get("BackendState", ""),
        "version": (st.get("Version") or "").split(" ")[0],
        "self": {"name": short_dns(me.get("DNSName")) or me.get("HostName", ""),
                 "host": me.get("HostName", ""), "dnsName": (me.get("DNSName") or "").rstrip("."),
                 "ips": ips, "ipv4": next((i for i in ips if ":" not in i), ""),
                 "relay": me.get("Relay", "")},
        "magicDNS": bool(tailnet.get("MagicDNSEnabled")),
        "suffix": st.get("MagicDNSSuffix", ""),
        "tailnet": tailnet.get("Name", ""),
        "peers": peers,
        "exitNode": next((p["name"] for p in peers if p["exitNode"]), ""),
        "exitNodeOptions": [p["name"] for p in peers if p["exitNodeOption"]],
        "health": st.get("Health") or [],
    }


# ---- regulatory domain ----
def parse_reg(text):
    """`iw reg get` -> the global country ('00' = the world domain, i.e.
    regulatory.db didn't load)."""
    m = re.search(r"^global\s*\ncountry (\w\w):\s*(\S*)", text or "", re.M)
    if not m:
        m = re.search(r"^country (\w\w):\s*(\S*)", text or "", re.M)
    if not m:
        return {"country": "", "dfs": ""}
    return {"country": m.group(1), "dfs": m.group(2)}


def iwd_country(text):
    m = re.search(r"^\s*Country\s*=\s*(\w+)", text or "", re.M)
    return m.group(1) if m else ""


# ---- main ----
def scan(dev_name, station_path, notes, wait=10.0):
    out, err, code = run(["iwctl", "station", dev_name, "scan"])
    if code != 0:
        notes.append("scan: " + (re.sub(r"\x1b\[[0-9;]*m", "", err or out).strip() or f"iwctl exit {code}"))
        return
    end = time.time() + wait
    time.sleep(0.5)
    while time.time() < end:
        o, _, c = run(["busctl", "--system", "--json=short", "get-property", IWD, station_path,
                       IWD + ".Station", "Scanning"])
        try:
            if c != 0 or not unwrap(json.loads(o)):
                return
        except ValueError:
            return
        time.sleep(0.5)


def collect(do_scan=False):
    notes = []
    out = {"notes": notes, "generated": time.strftime("%H:%M:%S")}

    # Wi-Fi
    objects = {}
    try:
        objects = busctl_call(IWD, "/", "org.freedesktop.DBus.ObjectManager", "GetManagedObjects") or {}
    except (RuntimeError, ValueError) as e:
        notes.append(f"iwd over D-Bus: {e}")
    path, dev, st = find_station(objects)
    if do_scan and dev and st:
        scan(dev.get("Name", ""), path, notes)
        try:
            objects = busctl_call(IWD, "/", "org.freedesktop.DBus.ObjectManager", "GetManagedObjects") or objects
        except (RuntimeError, ValueError):
            pass
        path, dev, st = find_station(objects)
    ordered, diag = [], {}
    if st:
        try:
            ordered = busctl_call(IWD, path, IWD + ".Station", "GetOrderedNetworks") or []
        except (RuntimeError, ValueError) as e:
            notes.append(f"iwd networks: {e}")
        if st.get("State") == "connected":
            try:
                diag = busctl_call(IWD, path, IWD + ".StationDiagnostic", "GetDiagnostics") or {}
            except (RuntimeError, ValueError):
                pass
    out["wifi"] = wifi(objects, ordered, diag)
    iface = dev.get("Name", "") if dev else ""

    a, _, c1 = run(["ip", "-j", "addr"])
    r, _, c2 = run(["ip", "-j", "route", "show", "default"])
    try:
        out["ip"] = addresses(json.loads(a) if c1 == 0 else [], json.loads(r) if c2 == 0 else [], iface)
    except ValueError:
        out["ip"] = {"ipv4": [], "ipv6": [], "gateway": ""}

    # DNS
    resolv = read(RESOLV)
    if resolv is None:
        notes.append(f"can't read {RESOLV}")
    lst, err, code = run(["resolvconf", "-l"])
    if code != 0:
        notes.append("resolvconf -l: " + (err.strip() or "failed"))
    conf_text = read(RESOLVCONF_CONF)
    out["dns"] = dns(resolv, parse_resolvconf_l(lst), parse_shell_vars(conf_text))

    # Tailscale
    t, err, code = run(["tailscale", "status", "--json"])
    if code is None:
        out["tailscale"] = None
        notes.append("tailscale isn't installed")
    else:
        try:
            out["tailscale"] = tailscale(json.loads(t))
        except ValueError:
            out["tailscale"] = None
            notes.append("tailscale status: " + ((err or t).strip().splitlines() or ["no output"])[-1])

    # regulatory domain
    reg, err, code = run(["iw", "reg", "get"])
    out["reg"] = dict(parse_reg(reg), regdb=os.path.exists(REGDB),
                      iwdCountry=iwd_country(read(IWD_CONF)))
    if code is None:
        notes.append("iw isn't installed: the regulatory domain is unknown")
    return out


def main(argv):
    json.dump(collect("--scan" in argv), sys.stdout)
    sys.stdout.write("\n")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
