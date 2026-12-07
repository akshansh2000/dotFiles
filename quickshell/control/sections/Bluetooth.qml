// Bluetooth (Control centre, 2026-12-07): the controller, the devices BlueZ
// knows (connected first, battery where BlueZ exposes one) and, for a
// connected audio device, its PipeWire profile - read-only here: the codec
// is the Audio section's job, so this links there instead of repeating it.
// Facts from scripts/bluetooth-status.py (BlueZ over D-Bus, pactl cards,
// WirePlumber's saved profiles; no root). Refreshed on load, on `r`, after
// every action and every 5 s while the window is visible (connections come
// and go on their own). Actions are plain bluetoothctl, as in the rofi menu
// (waybar/scripts/bt-menu.sh), shown before they run; disconnect and power
// off take two clicks. Pairing stays in the rofi menu. See docs/bluetooth.md.
import qs
import qs.services
import "../widgets"
import Quickshell
import Quickshell.Io
import QtQuick

Flickable {
	id: bt

	readonly property string scripts: Topics.root + "/quickshell/control/scripts/"
	readonly property string btMenu: Topics.root + "/waybar/scripts/bt-menu.sh"

	property var info: null
	property string error: ""
	property string armed: ""          // "power:" or "disconnect:<mac>", waiting for its second click
	property string lastCommand: ""
	property string lastResult: ""
	property int lastCode: 0

	// Asks the window to open another topic (ControlCentre.qml connects it).
	signal openTopic(string id, var arg)

	readonly property var ctrl: info ? info.controller : null
	readonly property var devices: info ? info.devices : []
	readonly property bool anyUnpaired: devices.some(d => !d.paired)

	contentHeight: page.implicitHeight + 24
	clip: true
	boundsBehavior: Flickable.StopAtBounds

	function refresh() {
		if (!reader.running)
			reader.running = true;
	}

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

	function label(d: var): string {
		return d.name || "(unnamed)";
	}

	// ---- processes ----
	Process {
		id: reader
		running: true
		command: ["python3", "-I", bt.scripts + "bluetooth-status.py"]
		stdout: StdioCollector {
			onStreamFinished: {
				try {
					bt.info = JSON.parse(text);
					bt.error = "";
				} catch (e) {
					bt.error = "bluetooth-status.py gave no usable output";
				}
			}
		}
		stderr: StdioCollector {
			onStreamFinished: if (text.trim() !== "") bt.error = text.trim().split("\n").pop()
		}
	}

	Process {
		id: job
		stdout: StdioCollector {
			onStreamFinished: {
				// bluetoothctl prints colour codes and "[CHG]" chatter; keep its last line
				const lines = text.replace(/\x1b\[[0-9;]*m/g, "").replace(/\r/g, "").trim().split("\n").filter(l => l.trim());
				bt.lastResult = lines.length ? lines[lines.length - 1].trim() : (bt.lastCode === 0 ? "done" : bt.lastResult);
			}
		}
		onExited: code => {
			bt.lastCode = code;
			if (code !== 0 && bt.lastResult === "running…")
				bt.lastResult = "failed (exit " + code + ")";
			else if (code === 0 && bt.lastResult === "running…")
				bt.lastResult = "done";
			// the bar's bluetooth module, now rather than at its next 3 s poll (signal 9, as the rofi menu does)
			Quickshell.execDetached(["pkill", "-RTMIN+9", "waybar"]);
			bt.refresh();
		}
	}

	Timer {
		id: disarm
		interval: 4000
		onTriggered: bt.armed = ""
	}

	Connections {
		target: Topics
		function onReloadsChanged() { bt.refresh(); }
	}

	// Only while this section is loaded AND the window is on screen.
	Timer {
		interval: 5000
		repeat: true
		running: !!bt.Window.window && bt.Window.window.visible
		onTriggered: if (!job.running) bt.refresh()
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
		width: bt.width - 14     // room for the scroll marker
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
					onClicked: bt.refresh()
				}
				MochaButton {
					text: "Open the Bluetooth menu"
					onClicked: Quickshell.execDetached([bt.btMenu])
				}
				Text {
					anchors.verticalCenter: parent.verticalCenter
					visible: bt.error !== ""
					text: bt.error
					color: Theme.red
					font.family: Theme.fontSans
					font.pixelSize: 13
				}
			}
			Command { text: "Bluetooth menu = " + bt.btMenu.replace(Topics.root, "~/.config") + " (rofi: scan, pair + trust + connect, remove)" }
			Repeater {
				model: bt.info ? bt.info.notes : []
				delegate: Calm {
					required property string modelData
					text: modelData
					color: Theme.yellow
				}
			}
		}

		// ---- controller ----
		Column {
			visible: !!bt.info
			width: parent.width
			spacing: 10

			Caption { text: "Controller" + (bt.ctrl ? "  ·  " + bt.ctrl.name + "  ·  " + bt.ctrl.address : "") }

			Calm {
				visible: !bt.ctrl
				font.italic: true
				text: "BlueZ shows no controller (is bluetoothd running? sudo sv status bluetoothd)"
			}

			Flow {
				visible: !!bt.ctrl
				width: parent.width
				spacing: 10
				Stat {
					label: "Power"
					value: bt.ctrl ? (bt.ctrl.powered ? "On" : "Off") : ""
					valueColor: bt.ctrl && bt.ctrl.powered ? Theme.green : Theme.overlay0
				}
				Stat { label: "Name"; value: bt.ctrl ? bt.ctrl.alias : "" }
				Stat { label: "Discoverable"; value: bt.ctrl ? (bt.ctrl.discoverable ? "yes" : "no") : "" }
				Stat { label: "Pairable"; value: bt.ctrl ? (bt.ctrl.pairable ? "yes" : "no") : "" }
				Stat {
					label: "Connected"
					value: String(bt.devices.filter(d => d.connected).length)
				}
			}

			// The A2DP / HFP UUIDs come from PipeWire's bluez5 plugin: without
			// them every connect fails (libspa-bluetooth, 2026-09-02).
			Text {
				visible: !!bt.ctrl
				width: parent.width
				wrapMode: Text.WrapAtWordBoundaryOrAnywhere
				text: !bt.ctrl ? ""
					: bt.ctrl.audioProfiles.indexOf("Audio Sink") >= 0
						? "Audio profiles registered: " + bt.ctrl.audioProfiles.join(", ")
						: "No Audio Sink profile registered: audio devices will pair, then fail to connect (br-connection-unknown). Is libspa-bluetooth installed, and wireplumber running?"
				color: !bt.ctrl ? Theme.text : bt.ctrl.audioProfiles.indexOf("Audio Sink") >= 0 ? Theme.subtext0 : Theme.red
				font.family: Theme.fontSans
				font.pixelSize: 13
			}

			Row {
				visible: !!bt.ctrl
				spacing: 10
				Small {
					readonly property bool on: !!bt.ctrl && bt.ctrl.powered
					text: on ? (bt.armed === "power:" ? "Confirm power off" : "Power off") : "Power on"
					active: bt.armed === "power:"
					enabled: !job.running
					onClicked: on ? bt.confirmOr("power:", "bluetoothctl power off", ["bluetoothctl", "power", "off"])
						: bt.act("bluetoothctl power on", ["bluetoothctl", "power", "on"])
				}
				Text {
					anchors.verticalCenter: parent.verticalCenter
					visible: bt.armed === "power:"
					text: "click again to run: bluetoothctl power off   (drops every connected device)"
					color: Theme.peach
					font.family: "monospace"
					font.pixelSize: 11
				}
			}
			Command { text: "same as: bluetoothctl show   ·   bluetoothctl show | grep -i uuid" }
		}

		// ---- the last action ----
		Column {
			visible: bt.lastCommand !== ""
			width: parent.width
			spacing: 2
			Command { text: "$ " + bt.lastCommand }
			Text {
				width: parent.width
				wrapMode: Text.WrapAnywhere
				text: bt.lastResult
				color: bt.lastResult === "done" || bt.lastResult.indexOf("successful") >= 0 ? Theme.green
					: bt.lastResult === "running…" ? Theme.subtext0 : Theme.yellow
				font.family: "monospace"
				font.pixelSize: 11
			}
		}

		// ---- devices ----
		Column {
			visible: !!bt.info
			width: parent.width
			spacing: 8

			Caption { text: "Devices  ·  " + bt.devices.length + "  ·  connected first"; bottomPadding: 2 }

			Calm {
				visible: bt.devices.length === 0
				font.italic: true
				text: "BlueZ knows no devices yet: pair one from the Bluetooth menu."
			}

			Repeater {
				model: bt.devices
				delegate: Rectangle {
					id: drow
					required property var modelData
					readonly property var d: modelData
					readonly property string key: "disconnect:" + d.address
					readonly property var card: d.card
					// WirePlumber's saved profile isn't the live one: e.g. back in
					// headset mode after a WirePlumber restart (2026-10-09).
					readonly property bool drift: !!card && d.savedProfile !== "" && card.profile !== d.savedProfile
					width: parent.width
					height: dcol.implicitHeight + 20
					radius: 8
					color: d.connected ? Theme.mantle : "transparent"
					border.width: d.connected ? 1 : 0
					border.color: Theme.surface0

					Column {
						id: dcol
						x: 14
						y: 10
						width: parent.width - 28
						spacing: 6

						Item {
							width: parent.width
							height: 28

							Row {
								anchors.verticalCenter: parent.verticalCenter
								spacing: 12
								Rectangle {
									width: 9
									height: 9
									radius: 4.5
									anchors.verticalCenter: parent.verticalCenter
									color: drow.d.connected ? Theme.green : Theme.overlay0
								}
								Text {
									anchors.verticalCenter: parent.verticalCenter
									text: bt.label(drow.d)
									color: drow.d.connected ? Theme.text : Theme.subtext0
									font.family: Theme.fontSans
									font.pixelSize: 14
								}
								Text {
									anchors.verticalCenter: parent.verticalCenter
									text: drow.d.address
									color: Theme.overlay0
									font.family: "monospace"
									font.pixelSize: 11
								}
								Tag {
									anchors.verticalCenter: parent.verticalCenter
									visible: drow.d.battery !== null
									text: "battery " + drow.d.battery + "%"
									tint: drow.d.battery !== null && drow.d.battery <= 20 ? Theme.yellow : Theme.green
								}
								Tag {
									anchors.verticalCenter: parent.verticalCenter
									text: drow.d.paired ? "paired" : "not paired"
									tint: drow.d.paired ? Theme.subtext0 : Theme.peach
								}
								Tag {
									anchors.verticalCenter: parent.verticalCenter
									visible: drow.d.trusted
									text: "trusted"
								}
								Tag {
									anchors.verticalCenter: parent.verticalCenter
									visible: drow.d.blocked
									text: "blocked"
									tint: Theme.red
								}
							}

							Row {
								anchors.right: parent.right
								anchors.verticalCenter: parent.verticalCenter
								spacing: 8
								Small {
									visible: !drow.d.connected
									text: "Connect"
									enabled: !job.running && !!bt.ctrl && bt.ctrl.powered
									onClicked: bt.act("bluetoothctl connect " + drow.d.address, ["bluetoothctl", "connect", drow.d.address])
								}
								Small {
									visible: drow.d.connected
									text: bt.armed === drow.key ? "Confirm disconnect" : "Disconnect"
									active: bt.armed === drow.key
									enabled: !job.running
									onClicked: bt.confirmOr(drow.key, "bluetoothctl disconnect " + drow.d.address,
										["bluetoothctl", "disconnect", drow.d.address])
								}
							}
						}

						Command {
							visible: bt.armed === drow.key
							text: "click again to run: bluetoothctl disconnect " + drow.d.address
							color: Theme.peach
						}

						// The live PipeWire profile of a connected audio device.
						Row {
							visible: drow.d.connected && !!drow.card
							spacing: 12
							Text {
								anchors.verticalCenter: parent.verticalCenter
								text: drow.card ? "PipeWire: " + (drow.card.codec ? drow.card.codec + "  ·  " : "") + drow.card.profile : ""
								color: Theme.text
								font.family: Theme.fontSans
								font.pixelSize: 13
							}
							Small {
								anchors.verticalCenter: parent.verticalCenter
								implicitHeight: 24
								text: "Change codec in Audio"
								onClicked: bt.openTopic("audio", null)
							}
						}
						Text {
							visible: drow.d.connected && !!drow.card && drow.card.description !== ""
							text: drow.card ? drow.card.description : ""
							color: Theme.overlay0
							font.family: Theme.fontSans
							font.pixelSize: 12
						}
						Calm {
							visible: drow.drift
							color: Theme.yellow
							text: drow.card ? "Not the saved profile (" + drow.d.savedProfile + "): after a WirePlumber restart a headset can come back in headset mode. Set it back in Audio." : ""
						}
						Calm {
							visible: drow.d.connected && drow.d.audio && !drow.card && !!bt.info && bt.info.pipewire
							text: "Connected, but PipeWire has no card for it yet (profiles still coming up?)."
						}
						Text {
							visible: !drow.d.connected && drow.d.savedProfile !== ""
							text: "saved profile: " + drow.d.savedProfile
							color: Theme.overlay0
							font.family: "monospace"
							font.pixelSize: 11
						}
					}
				}
			}
			Calm {
				visible: bt.anyUnpaired
				text: "Not paired = BlueZ holds no bond (link key) for it, only its name and trust: a connect may need a fresh pairing first, the Bluetooth menu's \"pair (+ trust + connect)\"."
			}
			Command {
				text: "bluetoothctl devices   ·   bluetoothctl info <mac>   ·   pactl list cards (bluez_card.*)   ·   saved: ~/.local/state/wireplumber/default-profile"
			}
		}
	}

	// Scroll position marker, only when there's something to scroll.
	Rectangle {
		visible: bt.contentHeight > bt.height
		x: bt.width - 6
		y: bt.contentY + bt.height * bt.visibleArea.yPosition
		width: 4
		height: Math.max(30, bt.height * bt.visibleArea.heightRatio)
		radius: 2
		color: Theme.surface1
	}
}
