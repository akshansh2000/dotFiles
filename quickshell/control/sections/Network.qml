// Network (Control centre, 2026-12-07): the Wi-Fi link, the networks in range
// and the known ones (iwd), DNS as it really is and where each server comes
// from, Tailscale, and the regulatory domain. Facts from
// scripts/network-status.py (iwd over D-Bus, ip, resolv.conf + resolvconf -l,
// tailscale status --json, iw reg get; no root). Refreshed on load, on `r`,
// after every action and every 10 s while the window is visible.
// Actions are plain iwctl, shown before they run. They work as the user
// because iwd's D-Bus policy (/usr/share/dbus-1/system.d/iwd-dbus.conf)
// lets group wheel talk to it. Disconnect and forget take two clicks. A
// network iwd doesn't know needs a passphrase: that stays in the rofi menu
// (waybar/scripts/wifi-menu.sh), so no secret ever passes through this app.
// See docs/network.md.
import qs
import qs.services
import "../widgets"
import Quickshell
import Quickshell.Io
import QtQuick

Flickable {
	id: net

	readonly property string scripts: Topics.root + "/quickshell/control/scripts/"
	readonly property string wifiMenu: Topics.root + "/waybar/scripts/wifi-menu.sh"

	property var info: null
	property string error: ""
	property string armed: ""          // "disconnect:" or "forget:<ssid>", waiting for its second click
	property string lastCommand: ""
	property string lastResult: ""
	property int lastCode: 0
	property bool showAllKnown: false
	property bool showAllInRange: false
	property bool copied: false

	// Shortcuts into `info` (null-safe for the first frames).
	readonly property var wifi: info ? info.wifi : null
	readonly property var dev: wifi ? wifi.device : null
	readonly property string iface: dev ? dev.name : ""
	readonly property var link: wifi ? wifi.link : null
	readonly property var ts: info ? info.tailscale : null
	readonly property var reg: info ? info.reg : null
	readonly property var dns: info ? info.dns : null

	contentHeight: page.implicitHeight + 24
	clip: true
	boundsBehavior: Flickable.StopAtBounds

	// ---- helpers ----
	function refresh(scan: bool) {
		if (reader.running)
			return;
		reader.command = ["python3", "-I", scripts + "network-status.py"].concat(scan ? ["--scan"] : []);
		reader.running = true;
	}

	function signalColor(dbm: var): color {
		if (dbm === null || dbm === undefined)
			return Theme.overlay0;
		return dbm >= -60 ? Theme.green : dbm >= -70 ? Theme.text : dbm >= -80 ? Theme.yellow : Theme.red;
	}

	// 0-4 bars, iwd-style: -60/-67/-74/-81 dBm steps.
	function bars(dbm: var): int {
		if (dbm === null || dbm === undefined)
			return 0;
		return dbm >= -60 ? 4 : dbm >= -67 ? 3 : dbm >= -74 ? 2 : dbm >= -81 ? 1 : 0;
	}

	function age(s: var): string {
		if (s === null || s === undefined || s < 0)
			return "—";
		if (s < 3600)
			return Math.floor(s / 60) + " min";
		if (s < 86400)
			return Math.floor(s / 3600) + " h " + Math.floor(s % 3600 / 60) + " min";
		return Math.floor(s / 86400) + " d " + Math.floor(s % 86400 / 3600) + " h";
	}

	function when(iso: string): string {
		const d = new Date(iso);
		if (isNaN(d))
			return "—";
		return Qt.formatDate(d, d.getFullYear() === new Date().getFullYear() ? "d MMM" : "d MMM yyyy");
	}

	// Run one iwctl action; its output (ANSI stripped) becomes the result.
	function act(label: string, args: var) {
		armed = "";
		lastCommand = label;
		lastResult = "running…";
		lastCode = 0;
		job.exec(["sh", "-c", '"$@" 2>&1', "sh"].concat(args));
	}

	function confirmOr(key: string, label: string, args: var) {
		if (armed === key)
			act(label, args);
		else {
			armed = key;
			disarm.restart();
		}
	}

	function connectTo(ssid: string) {
		act("iwctl station " + iface + " connect '" + ssid + "'", ["iwctl", "station", iface, "connect", ssid]);
	}

	function openMenu() {
		Quickshell.execDetached([wifiMenu]);
	}

	// ---- processes ----
	Process {
		id: reader
		running: true
		command: ["python3", "-I", net.scripts + "network-status.py"]
		stdout: StdioCollector {
			onStreamFinished: {
				try {
					net.info = JSON.parse(text);
					net.error = "";
				} catch (e) {
					net.error = "network-status.py gave no usable output";
				}
			}
		}
		stderr: StdioCollector {
			onStreamFinished: if (text.trim() !== "") net.error = text.trim().split("\n").pop()
		}
	}

	Process {
		id: job
		stdout: StdioCollector {
			onStreamFinished: {
				const out = text.replace(/\x1b\[[0-9;]*m/g, "").trim();
				net.lastResult = out || (net.lastCode === 0 ? "done" : net.lastResult);
			}
		}
		onExited: code => {
			net.lastCode = code;
			if (code !== 0 && net.lastResult === "running…")
				net.lastResult = "failed (exit " + code + ")";
			else if (code === 0 && net.lastResult === "running…")
				net.lastResult = "done";
			// the bar's wifi module, now rather than at its next 3 s poll (signal 8, as the rofi menu does)
			Quickshell.execDetached(["pkill", "-RTMIN+8", "waybar"]);
			net.refresh(false);
		}
	}

	Timer {
		id: disarm
		interval: 4000
		onTriggered: net.armed = ""
	}

	Connections {
		target: Topics
		function onReloadsChanged() { net.refresh(false); }
	}

	// Only while this section is loaded AND the window is on screen.
	Timer {
		interval: 10000
		repeat: true
		running: !!net.Window.window && net.Window.window.visible
		onTriggered: if (!job.running) net.refresh(false)
	}

	Timer {
		id: uncopy
		interval: 1500
		onTriggered: net.copied = false
	}

	// ---- components ----
	component Command: Text {
		color: Theme.overlay0
		font.family: "monospace"
		font.pixelSize: 11
		width: parent.width
		wrapMode: Text.WrapAnywhere
	}

	component Calm: Text {
		color: Theme.overlay0
		font.family: Theme.fontSans
		font.pixelSize: 13
		width: parent.width
		wrapMode: Text.WrapAtWordBoundaryOrAnywhere
	}

	component Stat: Rectangle {
		property string label
		property string value
		property color valueColor: Theme.text
		width: Math.max(130, statText.implicitWidth + 20)
		height: 64
		radius: 8
		color: Theme.mantle
		Column {
			anchors.fill: parent
			anchors.margins: 10
			spacing: 4
			Caption { text: label }
			Text {
				id: statText
				text: value
				color: valueColor
				font.family: Theme.fontSans
				font.pixelSize: 17
			}
		}
	}

	component Small: MochaButton {
		implicitWidth: Math.max(72, contentItem.implicitWidth + 22)
		implicitHeight: 28
	}

	// Four rising bars, lit up to `level`.
	component Bars: Row {
		property int level: 0
		property color tint: Theme.text
		spacing: 2
		Repeater {
			model: 4
			delegate: Rectangle {
				required property int index
				width: 4
				height: 5 + index * 3
				anchors.bottom: parent.bottom
				radius: 1
				color: index < parent.level ? parent.tint : Theme.surface1
			}
		}
	}

	component Tag: Rectangle {
		property string text
		property color tint: Theme.subtext0
		width: tagText.implicitWidth + 12
		height: 18
		radius: 4
		color: "transparent"
		border.width: 1
		border.color: tint
		Text {
			id: tagText
			anchors.centerIn: parent
			text: parent.text
			color: parent.tint
			font.family: Theme.fontSans
			font.pixelSize: 11
		}
	}

	Column {
		id: page
		width: net.width - 14     // room for the scroll marker
		spacing: 28

		// ---- top: refresh, the rofi menu, problems ----
		Column {
			width: parent.width
			spacing: 8

			Row {
				spacing: 12
				MochaButton {
					text: reader.running ? "Reading…" : "Refresh"
					enabled: !reader.running
					onClicked: net.refresh(false)
				}
				MochaButton {
					text: "Open the Wi-Fi menu"
					onClicked: net.openMenu()
				}
				Text {
					anchors.verticalCenter: parent.verticalCenter
					visible: net.error !== ""
					text: net.error
					color: Theme.red
					font.family: Theme.fontSans
					font.pixelSize: 13
				}
			}
			Command { text: "Wi-Fi menu = " + net.wifiMenu.replace(Topics.root, "~/.config") + " (rofi; the bar's wifi click)" }
			Repeater {
				model: net.info ? net.info.notes : []
				delegate: Calm {
					required property string modelData
					text: modelData
					color: Theme.yellow
				}
			}
		}

		// ---- Wi-Fi link ----
		Column {
			visible: !!net.info
			width: parent.width
			spacing: 10

			Caption { text: "Wi-Fi" + (net.dev ? "  ·  " + net.dev.name + "  ·  " + net.dev.model : "") }

			Calm {
				visible: !net.dev
				font.italic: true
				text: "iwd shows no Wi-Fi device (is iwd running? sudo sv status iwd)"
			}
			Calm {
				visible: !!net.dev && !net.dev.powered
				font.italic: true
				text: "Wi-Fi is off. The Wi-Fi menu turns it back on (iwctl device " + net.iface + " set-property Powered on)."
			}
			Calm {
				visible: !!net.dev && net.dev.powered && !net.link
				font.italic: true
				text: "Not connected (iwd: " + (net.wifi ? net.wifi.state : "") + "). Pick a known network below, or the Wi-Fi menu for a new one."
			}

			Flow {
				visible: !!net.link
				width: parent.width
				spacing: 10
				Stat { label: "Network"; value: net.link ? net.link.ssid : "" }
				Stat {
					label: "Signal"
					value: net.link && net.link.rssi !== null ? net.link.rssi + " dBm" : "—"
					valueColor: net.link ? net.signalColor(net.link.rssi) : Theme.text
				}
				Stat {
					label: "Band"
					value: net.link ? (net.link.band || "?") + (net.link.channel ? "  ·  ch " + net.link.channel : "") : ""
				}
				Stat { label: "Security"; value: net.link ? net.link.security || net.link.type : "" }
				Stat {
					label: "IPv4"
					value: net.info && net.info.ip.ipv4.length ? net.info.ip.ipv4[0].split("/")[0] : "none"
					valueColor: net.info && net.info.ip.ipv4.length ? Theme.text : Theme.yellow
				}
			}
			Text {
				visible: !!net.link
				width: parent.width
				wrapMode: Text.WrapAtWordBoundaryOrAnywhere
				text: !net.link ? "" : [
					net.link.mode,
					net.link.txMbit ? net.link.txMbit + " / " + net.link.rxMbit + " Mbit/s (tx / rx)" : "",
					net.link.frequency ? net.link.frequency + " MHz" : "",
					net.info.ip.gateway ? "gateway " + net.info.ip.gateway : "",
					"connected " + net.age(net.link.seconds)
				].filter(s => s).join("  ·  ")
				color: Theme.subtext0
				font.family: Theme.fontSans
				font.pixelSize: 13
			}
			Command {
				visible: !!net.info && net.info.ip.ipv6.length > 0
				text: "IPv6 " + (net.info ? net.info.ip.ipv6.join(", ") : "")
			}
			Row {
				visible: !!net.link
				spacing: 10
				Small {
					text: net.armed === "disconnect:" ? "Confirm disconnect" : "Disconnect"
					active: net.armed === "disconnect:"
					enabled: !job.running
					onClicked: net.confirmOr("disconnect:", "iwctl station " + net.iface + " disconnect",
						["iwctl", "station", net.iface, "disconnect"])
				}
				Text {
					anchors.verticalCenter: parent.verticalCenter
					text: net.armed === "disconnect:"
						? "click again to run: iwctl station " + net.iface + " disconnect"
						: "station-wide; iwd then stops autoconnecting until the next explicit connect"
					color: net.armed === "disconnect:" ? Theme.peach : Theme.overlay0
					font.family: net.armed === "disconnect:" ? "monospace" : Theme.fontSans
					font.pixelSize: net.armed === "disconnect:" ? 11 : 12
				}
			}
			Command { text: "same as: iwctl station " + (net.iface || "wlp2s0") + " show   ·   ip addr show " + (net.iface || "wlp2s0") }
		}

		// ---- the last action ----
		Column {
			visible: net.lastCommand !== ""
			width: parent.width
			spacing: 2
			Command { text: "$ " + net.lastCommand }
			Text {
				width: parent.width
				wrapMode: Text.WrapAnywhere
				text: net.lastResult
				color: net.lastResult === "done" ? Theme.green
					: net.lastResult === "running…" ? Theme.subtext0 : Theme.yellow
				font.family: "monospace"
				font.pixelSize: 11
			}
		}

		// ---- networks in range ----
		Column {
			visible: !!net.dev && net.dev.powered
			width: parent.width
			spacing: 6

			Row {
				spacing: 12
				Caption {
					anchors.verticalCenter: parent.verticalCenter
					text: "In range  ·  " + (net.wifi ? net.wifi.networks.length : 0) + "  ·  iwd's order"
				}
				Small {
					text: reader.running && reader.command.indexOf("--scan") >= 0 ? "Scanning…" : "Scan"
					enabled: !reader.running
					onClicked: net.refresh(true)
				}
			}

			Repeater {
				model: !net.wifi ? [] : net.showAllInRange ? net.wifi.networks : net.wifi.networks.slice(0, 6)
				delegate: Rectangle {
					id: nrow
					required property var modelData
					width: parent.width
					height: 34
					radius: 6
					color: modelData.connected ? Theme.surface0 : (nhover.hovered ? Theme.crust : "transparent")
					border.width: modelData.connected ? 1 : 0
					border.color: Theme.mauve

					HoverHandler { id: nhover }

					Bars {
						id: nbars
						x: 12
						anchors.verticalCenter: parent.verticalCenter
						level: net.bars(nrow.modelData.dbm)
						tint: net.signalColor(nrow.modelData.dbm)
					}
					Text {
						id: ndbm
						x: 40
						width: 66
						anchors.verticalCenter: parent.verticalCenter
						text: nrow.modelData.dbm !== null ? nrow.modelData.dbm + " dBm" : ""
						color: Theme.overlay0
						font.family: "monospace"
						font.pixelSize: 11
					}
					Text {
						x: 112
						width: nrow.width - 112 - nright.width - 20
						anchors.verticalCenter: parent.verticalCenter
						text: nrow.modelData.name + "   " + nrow.modelData.type
						color: nrow.modelData.connected ? Theme.text : Theme.subtext0
						font.family: Theme.fontSans
						font.pixelSize: 13
						elide: Text.ElideRight
					}
					Row {
						id: nright
						anchors.right: parent.right
						anchors.rightMargin: 8
						anchors.verticalCenter: parent.verticalCenter
						spacing: 8
						Tag {
							anchors.verticalCenter: parent.verticalCenter
							visible: nrow.modelData.connected
							text: "connected"
							tint: Theme.green
						}
						Tag {
							anchors.verticalCenter: parent.verticalCenter
							visible: nrow.modelData.known && !nrow.modelData.connected
							text: "known"
						}
						// Known: iwd has the credentials, a plain connect (it also
						// re-arms autoconnect). New: the passphrase prompt is the
						// rofi menu's job.
						Small {
							visible: !nrow.modelData.connected && (nrow.modelData.known || nhover.hovered)
							implicitHeight: 24
							text: nrow.modelData.known ? "Connect" : "Wi-Fi menu…"
							enabled: !job.running
							onClicked: nrow.modelData.known ? net.connectTo(nrow.modelData.name) : net.openMenu()
						}
					}
				}
			}
			Small {
				visible: !!net.wifi && net.wifi.networks.length > 6
				text: net.showAllInRange ? "Show fewer" : "Show all " + (net.wifi ? net.wifi.networks.length : 0)
				onClicked: net.showAllInRange = !net.showAllInRange
			}
			Calm {
				visible: !!net.wifi && net.wifi.networks.length === 0
				font.italic: true
				text: "Nothing in range yet: Scan asks iwd to look again."
			}
			Command {
				text: "list: iwctl station " + net.iface + " get-networks rssi-dbms   ·   Scan = iwctl station " + net.iface
					+ " scan   ·   Connect (known only) = iwctl station " + net.iface + " connect <ssid>"
			}
		}

		// ---- DNS ----
		Column {
			visible: !!net.dns
			width: parent.width
			spacing: 6

			Caption { text: "DNS  ·  /etc/resolv.conf"; bottomPadding: 4 }

			Repeater {
				model: net.dns ? net.dns.servers : []
				delegate: Row {
					required property var modelData
					required property int index
					spacing: 14
					opacity: modelData.used ? 1 : 0.55
					Text {
						width: 20
						text: (index + 1) + "."
						color: Theme.overlay0
						font.family: Theme.fontSans
						font.pixelSize: 13
					}
					Text {
						width: 190
						text: modelData.addr
						color: Theme.text
						font.family: "monospace"
						font.pixelSize: 13
					}
					Text {
						text: modelData.origin + (modelData.used ? "" : "   (unused: glibc reads only the first 3)")
						color: modelData.origin === "Tailscale MagicDNS" ? Theme.blue
							: modelData.origin === "unknown" ? Theme.yellow : Theme.subtext0
						font.family: Theme.fontSans
						font.pixelSize: 13
					}
				}
			}
			Calm {
				visible: !!net.dns && net.dns.servers.length === 0
				color: Theme.yellow
				text: "No nameservers in /etc/resolv.conf: names won't resolve."
			}
			Text {
				visible: !!net.dns && net.dns.search.length > 0
				topPadding: 4
				text: "search  " + (net.dns ? net.dns.search.join(" ") : "")
				color: Theme.subtext0
				font.family: "monospace"
				font.pixelSize: 12
			}
			Repeater {
				model: net.dns ? net.dns.sources.filter(s => s.denied) : []
				delegate: Calm {
					required property var modelData
					text: modelData.name + " offered " + modelData.nameservers.join(", ")
						+ ": kept out by deny_interfaces=\"" + modelData.denyRule + "\" (/etc/resolvconf.conf)"
				}
			}
			Command { text: "cat /etc/resolv.conf   ·   resolvconf -l   ·   after editing /etc/resolvconf.conf: sudo resolvconf -u" }
		}

		// ---- Tailscale ----
		Column {
			width: parent.width
			spacing: 10

			Caption { text: "Tailscale" + (net.ts ? "  ·  " + net.ts.version + "  ·  " + net.ts.tailnet : "") }

			Calm {
				visible: !!net.info && !net.ts
				font.italic: true
				text: "tailscale status gave nothing (is tailscaled up? sudo sv status tailscaled)"
			}

			Flow {
				visible: !!net.ts
				width: parent.width
				spacing: 10
				Stat {
					label: "State"
					value: net.ts ? net.ts.state : ""
					valueColor: net.ts && net.ts.state === "Running" ? Theme.green : Theme.yellow
				}
				Stat { label: "This laptop"; value: net.ts ? net.ts.self.name + (net.ts.self.ipv4 ? "  ·  " + net.ts.self.ipv4 : "") : "" }
				Stat { label: "Exit node"; value: net.ts ? (net.ts.exitNode || "none") : "" }
				Stat {
					label: "MagicDNS"
					value: net.ts ? (net.ts.magicDNS ? "on" : "off") : ""
					valueColor: net.ts && net.ts.state === "Running" && net.ts.magicDNS && net.dns && net.dns.servers.length
						&& net.dns.servers[0].origin !== "Tailscale MagicDNS" ? Theme.yellow : Theme.text
				}
			}
			Row {
				visible: !!net.ts && net.ts.self.ipv4 !== ""
				spacing: 10
				Small {
					text: net.copied ? "Copied" : "Copy " + (net.ts ? net.ts.self.ipv4 : "")
					onClicked: {
						Quickshell.execDetached(["wl-copy", "--", net.ts.self.ipv4]);
						net.copied = true;
						uncopy.restart();
					}
				}
				Text {
					anchors.verticalCenter: parent.verticalCenter
					text: net.ts ? net.ts.self.dnsName : ""
					color: Theme.overlay0
					font.family: "monospace"
					font.pixelSize: 11
				}
			}
			// MagicDNS on but not first in resolv.conf: the 2026-11-25 breakage.
			Calm {
				visible: !!net.ts && net.ts.state === "Running" && net.ts.magicDNS && !!net.dns && net.dns.servers.length > 0
					&& net.dns.servers[0].origin !== "Tailscale MagicDNS"
				color: Theme.yellow
				text: "MagicDNS is on but 100.100.100.100 isn't the first nameserver: *.ts.net names may fail (name_servers= instead of name_servers_append= in /etc/resolvconf.conf?)."
			}
			Repeater {
				model: net.ts ? net.ts.health : []
				delegate: Calm {
					required property string modelData
					text: modelData
					color: Theme.yellow
				}
			}

			Repeater {
				model: net.ts ? net.ts.peers : []
				delegate: Row {
					required property var modelData
					spacing: 14
					opacity: modelData.online ? 1 : 0.55
					Rectangle {
						width: 9
						height: 9
						radius: 4.5
						anchors.verticalCenter: parent.verticalCenter
						color: modelData.online ? Theme.green : Theme.overlay0
					}
					Text {
						width: 120
						text: modelData.name
						color: Theme.text
						font.family: Theme.fontSans
						font.pixelSize: 13
						elide: Text.ElideRight
					}
					Text {
						width: 70
						text: modelData.os
						color: Theme.subtext0
						font.family: Theme.fontSans
						font.pixelSize: 13
					}
					Text {
						width: 120
						text: modelData.ip
						color: Theme.subtext0
						font.family: "monospace"
						font.pixelSize: 12
					}
					Text {
						text: (modelData.online ? modelData.connection : "offline")
							+ (modelData.exitNode ? "  ·  exit node" : modelData.exitNodeOption ? "  ·  offers exit node" : "")
						color: Theme.overlay0
						font.family: Theme.fontSans
						font.pixelSize: 12
					}
				}
			}
			Command { text: "tailscale status --json   (operator=akshansh: no sudo)" }
		}

		// ---- known networks ----
		Column {
			visible: !!net.wifi
			width: parent.width
			spacing: 4

			readonly property var known: net.wifi ? net.wifi.known : []
			readonly property var shown: net.showAllKnown ? known : known.slice(0, 8)

			Caption {
				text: "Known networks  ·  " + parent.known.length + "  ·  newest first"
				bottomPadding: 4
			}

			Repeater {
				model: parent.shown
				delegate: Rectangle {
					id: krow
					required property var modelData
					readonly property string key: "forget:" + modelData.name
					width: parent.width
					height: 30
					radius: 6
					color: khover.hovered || net.armed === key ? Theme.crust : "transparent"

					HoverHandler { id: khover }

					Text {
						x: 12
						width: 96
						anchors.verticalCenter: parent.verticalCenter
						text: net.when(krow.modelData.last)
						color: Theme.overlay0
						font.family: Theme.fontSans
						font.pixelSize: 12
					}
					Text {
						x: 112
						width: krow.width - 112 - kright.width - 20
						anchors.verticalCenter: parent.verticalCenter
						text: krow.modelData.name + "   " + krow.modelData.type
							+ (krow.modelData.hidden ? "   hidden" : "")
							+ (krow.modelData.autoconnect ? "" : "   no autoconnect")
						color: Theme.subtext0
						font.family: Theme.fontSans
						font.pixelSize: 13
						elide: Text.ElideRight
					}
					Row {
						id: kright
						anchors.right: parent.right
						anchors.rightMargin: 8
						anchors.verticalCenter: parent.verticalCenter
						spacing: 8
						Text {
							anchors.verticalCenter: parent.verticalCenter
							visible: net.armed === krow.key
							text: "click again: iwctl known-networks '" + krow.modelData.name + "' forget"
							color: Theme.peach
							font.family: "monospace"
							font.pixelSize: 11
						}
						Small {
							visible: khover.hovered || net.armed === krow.key
							implicitHeight: 24
							text: net.armed === krow.key ? "Confirm forget" : "Forget"
							active: net.armed === krow.key
							enabled: !job.running
							onClicked: net.confirmOr(krow.key,
								"iwctl known-networks '" + krow.modelData.name + "' forget",
								["iwctl", "known-networks", krow.modelData.name, "forget"])
						}
					}
				}
			}
			Small {
				visible: parent.known.length > 8
				text: net.showAllKnown ? "Show fewer" : "Show all " + parent.known.length
				onClicked: net.showAllKnown = !net.showAllKnown
			}
			Command { text: "iwctl known-networks list   (the files are in /var/lib/iwd, root-only; iwd answers over D-Bus)" }
		}

		// ---- regulatory domain ----
		Column {
			visible: !!net.reg
			width: parent.width
			spacing: 6

			readonly property bool world: !!net.reg && net.reg.country === "00"

			Caption { text: "Regulatory domain" }
			Text {
				width: parent.width
				wrapMode: Text.WrapAtWordBoundaryOrAnywhere
				text: !net.reg ? "" : "country " + (net.reg.country || "?")
					+ "  ·  iwd Country=" + (net.reg.iwdCountry || "unset")
					+ "  ·  regulatory.db " + (net.reg.regdb ? "present" : "MISSING")
				color: parent.world || (net.reg && !net.reg.regdb) ? Theme.red : Theme.text
				font.family: Theme.fontSans
				font.pixelSize: 13
			}
			Calm {
				visible: parent.world
				color: Theme.red
				text: "Country 00 = the world domain: every 5 GHz band is passive-scan, so connects after boot take ~17 s. Install wireless-regdb, then reboot (cfg80211 reads regulatory.db only once)."
			}
			Command { text: "iw reg get   ·   /lib/firmware/regulatory.db (wireless-regdb)   ·   Country= in /etc/iwd/main.conf" }
		}
	}

	// Scroll position marker, only when there's something to scroll.
	Rectangle {
		visible: net.contentHeight > net.height
		x: net.width - 6
		y: net.contentY + net.height * net.visibleArea.yPosition
		width: 4
		height: Math.max(30, net.height * net.visibleArea.heightRatio)
		radius: 2
		color: Theme.surface1
	}
}
