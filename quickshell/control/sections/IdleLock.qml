// Idle, lock & lid (Control centre, 2026-12-07). The idle ladder as the
// swayidle run file really has it, whether something holds it off, the lid
// and key policy elogind actually runs with, and the sleep state. Facts come
// from scripts/idle-lock-status.py (no root); refreshed on load, on `r`, on
// Refresh, and every 5 s while the window is visible (an inhibit comes and
// goes with a video). Three actions, each showing its command: lock now,
// screen off now (scripts/idle-lock-screen-off.sh, the session menu's
// one-shot swayidle) and keep awake (scripts/idle-lock-keep-awake.py, the
// same ScreenSaver inhibit Firefox takes). See docs/idle-lock.md.
import qs
import qs.services
import "../widgets"
import Quickshell
import Quickshell.Io
import QtQuick

Flickable {
	id: il

	readonly property string home: Quickshell.env("HOME")
	readonly property string scripts: Topics.root + "/quickshell/control/scripts/"
	readonly property string openPath: Topics.root + "/quickshell/control/open-path.sh"
	readonly property string lockScript: home + "/.config/waylock/lock.sh"

	property var info: null
	property string error: ""
	property string lastCommand: ""
	property string lastResult: ""

	// Shortcuts into `info`, null-safe for the first frames.
	readonly property var ladder: info ? info.ladder : null
	readonly property var inh: info ? info.inhibit : null
	readonly property var lg: info ? info.logind : null
	readonly property var sl: info ? info.sleep : null
	readonly property bool keepAwake: !!info && info.keepAwake > 0
	readonly property string ladderState: !info ? ""
		: info.inhibit.paused ? "paused"
		: info.services.swayidle.state === "run" ? "running"
		: info.services.swayidle.state
	readonly property int maxAfter: ladder && ladder.steps.length ? ladder.steps[ladder.steps.length - 1].after : 0

	contentWidth: width
	contentHeight: page.implicitHeight + 24
	clip: true
	boundsBehavior: Flickable.StopAtBounds

	// ---- helpers ----
	function tilde(p: string): string {
		return p.startsWith(home) ? "~" + p.slice(home.length) : p;
	}

	// The run files say $HOME; show it the way the user types it.
	function cmdText(c: string): string {
		return c.replace(/^\$HOME/, "~").replace(/ \$HOME/g, " ~");
	}

	function dur(s: int): string {
		if (s < 60)
			return s + " s";
		if (s < 3600)
			return (s % 60 ? (s / 60).toFixed(1) : s / 60) + " min";
		return (s % 3600 ? (s / 3600).toFixed(1) : s / 3600) + " h";
	}

	function gib(b: real): string {
		return (b / 1073741824).toFixed(0) + " GiB";
	}

	function refresh() {
		if (!status.running)
			status.running = true;
	}

	function act(label: string, argv: var, shown: string) {
		lastCommand = shown;
		lastResult = label;
		Quickshell.execDetached(argv);
		Qt.callLater(refresh);
	}

	function lockNow() {
		act("locking…", [lockScript], "~/.config/waylock/lock.sh");
	}

	function screenOff() {
		act("screen off in 1 s; any input brings it back", [scripts + "idle-lock-screen-off.sh"],
			tilde(scripts) + "idle-lock-screen-off.sh");
	}

	function setKeepAwake(on: bool) {
		const verb = on ? "on" : "off";
		lastCommand = "python3 -I " + tilde(scripts) + "idle-lock-keep-awake.py " + verb;
		lastResult = "working…";
		keeper.command = ["python3", "-I", scripts + "idle-lock-keep-awake.py", verb];
		keeper.running = true;
	}

	// ---- processes ----
	Process {
		id: status
		running: true
		command: ["python3", "-I", il.scripts + "idle-lock-status.py"]
		stdout: StdioCollector {
			onStreamFinished: {
				if (text.trim() === "")
					return;
				try {
					il.info = JSON.parse(text);
					il.error = "";
				} catch (e) {
					il.error = "idle-lock-status.py gave unreadable output";
				}
			}
		}
		stderr: StdioCollector { id: statusErr }
		onExited: code => {
			if (code !== 0)
				il.error = "idle-lock-status.py failed (exit " + code + "): " + statusErr.text.trim().split("\n").pop();
		}
	}

	Process {
		id: keeper
		stdout: StdioCollector { id: keeperOut }
		stderr: StdioCollector { id: keeperErr }
		onExited: code => {
			il.lastResult = code === 0 ? keeperOut.text.trim() : (keeperErr.text.trim() || "failed (exit " + code + ")");
			// the click broke the toggle's binding; the next status read decides
			keepToggle.checked = Qt.binding(() => il.keepAwake);
			il.refresh();
		}
	}

	Connections {
		target: Topics
		function onReloadsChanged() { il.refresh(); }
	}

	// Only while this section is loaded AND the window is on screen.
	Timer {
		interval: 5000
		repeat: true
		running: !!il.Window.window && il.Window.window.visible
		onTriggered: il.refresh()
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
		width: 150
		height: 64
		radius: 8
		color: Theme.mantle
		Column {
			anchors.fill: parent
			anchors.margins: 10
			spacing: 4
			Caption { text: label }
			Text {
				width: parent.width
				elide: Text.ElideRight
				text: value
				color: valueColor
				font.family: Theme.fontSans
				font.pixelSize: 17
			}
		}
	}

	component Card: Rectangle {
		default property alias body: inner.data
		width: parent.width
		height: inner.implicitHeight + 28
		radius: 8
		color: Theme.mantle
		Column {
			id: inner
			x: 14
			y: 14
			width: parent.width - 28
			spacing: 8
		}
	}

	component PathLink: Text {
		id: pl
		property string target: ""
		color: ma.containsMouse ? Theme.mauve : Theme.subtext0
		font.underline: ma.containsMouse
		font.family: "monospace"
		font.pixelSize: 12
		elide: Text.ElideMiddle
		MouseArea {
			id: ma
			anchors.fill: parent
			hoverEnabled: true
			cursorShape: Qt.PointingHandCursor
			onClicked: Quickshell.execDetached([il.openPath, pl.target])
		}
	}

	component Small: MochaButton {
		implicitWidth: Math.max(72, contentItem.implicitWidth + 22)
		implicitHeight: 28
	}

	Column {
		id: page
		width: il.width - 14     // room for the scroll marker
		spacing: 26

		// ---- at a glance ----
		Column {
			width: parent.width
			spacing: 10

			Row {
				spacing: 12
				MochaButton {
					text: status.running ? "Reading…" : "Refresh"
					enabled: !status.running
					onClicked: il.refresh()
				}
				Text {
					anchors.verticalCenter: parent.verticalCenter
					visible: il.error !== ""
					text: il.error
					color: Theme.red
					font.family: Theme.fontSans
					font.pixelSize: 13
				}
			}

			Flow {
				visible: !!il.info
				width: parent.width
				spacing: 10
				Stat {
					label: "Idle ladder"
					value: il.ladderState === "paused" ? "paused"
						: il.ladderState === "running" ? "running" : il.ladderState
					valueColor: il.ladderState === "running" ? Theme.green
						: il.ladderState === "paused" ? Theme.yellow : Theme.red
				}
				Stat {
					label: "Keep awake"
					value: il.keepAwake ? "on" : "off"
					valueColor: il.keepAwake ? Theme.yellow : Theme.text
				}
				Stat {
					label: "Lid close now"
					value: il.lg && il.lg.lidAction ? il.lg.lidAction : "—"
				}
				Stat {
					label: "Sleep mode"
					value: il.sl && il.sl.current ? il.sl.current : "—"
					valueColor: il.sl && il.sl.current === "s2idle" ? Theme.peach : Theme.text
				}
				Stat {
					label: "Locked"
					value: il.info && il.info.locked ? "yes" : "no"
				}
			}
		}

		// ---- the ladder ----
		Column {
			width: parent.width
			spacing: 10
			visible: !!il.ladder

			Row {
				spacing: 10
				Caption {
					anchors.verticalCenter: parent.verticalCenter
					text: "Idle ladder"
				}
				PathLink {
					anchors.verticalCenter: parent.verticalCenter
					text: il.ladder ? il.tilde(il.ladder.file) : ""
					target: il.ladder ? il.ladder.file : ""
				}
			}

			Calm {
				visible: !!il.ladder && il.ladder.error !== ""
				text: il.ladder ? "Couldn't read the timeouts: " + il.ladder.error : ""
				color: Theme.yellow
			}

			Card {
				visible: !!il.ladder && il.ladder.steps.length > 0

				// A time line: each step at its place, scaled to the last one.
				Item {
					id: track
					width: parent.width
					height: 64
					readonly property real x0: 20
					readonly property real span: width - 2 * x0

					Rectangle {
						x: track.x0
						y: 14
						width: track.span
						height: 4
						radius: 2
						color: Theme.surface0
						opacity: il.ladderState === "running" ? 1 : 0.4
					}
					Text {
						x: 0
						y: 30
						text: "idle"
						color: Theme.overlay0
						font.family: Theme.fontSans
						font.pixelSize: 11
					}
					Repeater {
						model: il.ladder ? il.ladder.steps : []
						delegate: Item {
							id: stepMark
							required property var modelData
							required property int index
							readonly property real cx: track.x0 + track.span * modelData.after / Math.max(1, il.maxAfter)
							Rectangle {
								x: stepMark.cx - 7
								y: 9
								width: 14
								height: 14
								radius: 7
								color: stepMark.modelData.cmd.indexOf("lock.sh") >= 0 ? Theme.mauve : Theme.blue
								border.width: 2
								border.color: Theme.mantle
								opacity: il.ladderState === "running" ? 1 : 0.4
							}
							Column {
								y: 30
								x: Math.max(0, Math.min(track.width - width, stepMark.cx - width / 2))
								spacing: 1
								Text {
									anchors.horizontalCenter: parent.horizontalCenter
									text: il.dur(stepMark.modelData.after)
									color: Theme.text
									font.family: Theme.fontSans
									font.pixelSize: 13
									font.bold: true
								}
								Text {
									anchors.horizontalCenter: parent.horizontalCenter
									text: stepMark.modelData.label
									color: Theme.subtext0
									font.family: Theme.fontSans
									font.pixelSize: 11
								}
							}
						}
					}
				}

				// The exact commands, step by step.
				Repeater {
					model: il.ladder ? il.ladder.steps : []
					delegate: Command {
						required property var modelData
						text: "timeout " + modelData.after + "  " + il.cmdText(modelData.cmd)
							+ (modelData.resume ? "   ·   resume " + il.cmdText(modelData.resume) : "")
					}
				}
				Calm {
					text: "No suspend step: on battery the machine sits locked with the screen off. elogind's IdleAction is "
						+ (il.lg ? il.lg.settings.find(r => r.key === "IdleAction").live || "?" : "?") + " to match."
				}
			}

			// The never-paused half: swayidle-sleep's hooks.
			Card {
				visible: !!il.info && il.info.sleepHooks.hooks.length > 0
				Row {
					spacing: 10
					Text {
						text: "Sleep hooks"
						color: Theme.text
						font.family: Theme.fontSans
						font.pixelSize: 13
						font.bold: true
					}
					PathLink {
						text: il.info ? il.tilde(il.info.sleepHooks.file) : ""
						target: il.info ? il.info.sleepHooks.file : ""
					}
				}
				Repeater {
					model: il.info ? il.info.sleepHooks.hooks : []
					delegate: Row {
						required property var modelData
						width: parent.width
						spacing: 12
						Text {
							width: 110
							text: modelData.event
							color: Theme.overlay0
							font.family: Theme.fontSans
							font.pixelSize: 13
						}
						Text {
							width: parent.width - 122
							text: modelData.label + "   <font color='" + Theme.overlay0 + "'>" + il.cmdText(modelData.cmd) + "</font>"
							textFormat: Text.StyledText
							color: Theme.text
							font.family: Theme.fontSans
							font.pixelSize: 13
							wrapMode: Text.WrapAtWordBoundaryOrAnywhere
						}
					}
				}
				Calm {
					text: "Never paused, so a lid closed during a video still locks before sleeping. The lock "
						+ ((il.lg ? il.lg.inhibitors : []).some(i => i.who === "swayidle" && i.what.indexOf("sleep") >= 0)
							? "is armed: swayidle holds elogind's sleep delay lock."
							: "is NOT armed: no swayidle sleep delay lock in elogind's inhibitor list.")
					color: (il.lg ? il.lg.inhibitors : []).some(i => i.who === "swayidle") ? Theme.overlay0 : Theme.red
				}
			}
		}

		// ---- inhibit + actions ----
		Column {
			width: parent.width
			spacing: 10
			visible: !!il.info

			Caption { text: "Hold off & act" }

			Card {
				Text {
					width: parent.width
					wrapMode: Text.WrapAtWordBoundaryOrAnywhere
					text: !il.inh ? ""
						: il.inh.paused ? "The ladder is paused: something asked org.freedesktop.ScreenSaver to inhibit it."
						: il.ladderState === "running" ? "The ladder is running: nothing holds it off through D-Bus."
						: "The ladder service is " + il.ladderState + ", and screensaver-inhibit didn't stop it."
					color: il.inh && il.inh.paused ? Theme.yellow : il.ladderState === "running" ? Theme.text : Theme.red
					font.family: Theme.fontSans
					font.pixelSize: 13
				}
				Repeater {
					model: il.inh ? il.inh.holders : []
					delegate: Text {
						required property var modelData
						width: parent.width
						elide: Text.ElideRight
						text: "#" + modelData.cookie + "   " + modelData.app + " · " + modelData.reason
							+ "   <font color='" + Theme.overlay0 + "'>" + modelData.sender + "</font>"
						textFormat: Text.StyledText
						color: Theme.text
						font.family: Theme.fontSans
						font.pixelSize: 13
					}
				}
				Calm {
					text: (il.inh && !il.inh.logKnown ? "Who holds it is unknown: screensaver-inhibit's start isn't in "
						+ il.inh.log + " any more. " : "")
						+ "mpv holds idle off through Wayland's idle-inhibit protocol instead, which river reports to no one, so it never shows here."
				}

				Row {
					spacing: 14
					topPadding: 4
					MochaToggle {
						id: keepToggle
						text: "Keep awake"
						checked: il.keepAwake
						enabled: !keeper.running && !!il.info && il.info.services["screensaver-inhibit"].state === "run"
						onToggled: il.setKeepAwake(checked)
					}
					Text {
						anchors.verticalCenter: parent.verticalCenter
						width: page.width - keepToggle.width - 60
						wrapMode: Text.WrapAtWordBoundaryOrAnywhere
						text: "pauses the whole ladder, the 30-min lock too, until you turn it off; the lid on battery still suspends (and locks)"
						color: Theme.overlay0
						font.family: Theme.fontSans
						font.pixelSize: 12
					}
				}
				Command {
					text: "python3 -I " + il.tilde(il.scripts) + "idle-lock-keep-awake.py " + (il.keepAwake ? "off" : "on")
				}

				Row {
					spacing: 8
					topPadding: 6
					MochaButton {
						text: "Lock now"
						onClicked: il.lockNow()
					}
					MochaButton {
						text: "Screen off now"
						onClicked: il.screenOff()
					}
				}
				Command {
					text: "~/.config/waylock/lock.sh   ·   " + il.tilde(il.scripts) + "idle-lock-screen-off.sh"
				}
				Text {
					visible: il.lastCommand !== ""
					width: parent.width
					wrapMode: Text.WrapAnywhere
					text: "$ " + il.lastCommand + "   →   " + il.lastResult
					color: Theme.subtext0
					font.family: "monospace"
					font.pixelSize: 11
				}
			}
		}

		// ---- lid & keys: elogind ----
		Column {
			width: parent.width
			spacing: 10
			visible: !!il.lg

			Row {
				spacing: 10
				Caption {
					anchors.verticalCenter: parent.verticalCenter
					text: "Lid & keys (elogind)"
				}
				PathLink {
					anchors.verticalCenter: parent.verticalCenter
					text: il.lg ? il.lg.conf : ""
					target: il.lg ? il.lg.conf : ""
				}
			}

			Card {
				Calm {
					visible: !!il.lg && !il.lg.reachable
					text: "elogind didn't answer (busctl get-property on login1): the live column is empty."
					color: Theme.yellow
				}

				// key | in use | default | set in file
				Row {
					spacing: 10
					Repeater {
						model: ["Setting", "In use", "Default", "In the file"]
						delegate: Caption {
							required property string modelData
							required property int index
							width: [250, 110, 110, 150][index]
							text: modelData
						}
					}
				}
				Repeater {
					model: il.lg ? il.lg.settings : []
					delegate: Row {
						id: srow
						required property var modelData
						spacing: 10
						readonly property color tint: modelData.pending ? Theme.yellow : modelData.changed ? Theme.mauve : Theme.text
						Text {
							width: 250
							text: srow.modelData.key
							color: srow.modelData.changed ? Theme.mauve : Theme.subtext0
							font.family: "monospace"
							font.pixelSize: 12
							font.bold: srow.modelData.changed
						}
						Text {
							width: 110
							text: srow.modelData.live || "—"
							color: srow.tint
							font.family: "monospace"
							font.pixelSize: 12
						}
						Text {
							width: 110
							text: srow.modelData.default || "—"
							color: Theme.overlay0
							font.family: "monospace"
							font.pixelSize: 12
						}
						Text {
							width: 150
							text: srow.modelData.set === "" ? "" : srow.modelData.set + (srow.modelData.pending ? "  (reboot)" : "")
							color: srow.tint
							font.family: "monospace"
							font.pixelSize: 12
						}
					}
				}

				Calm {
					topPadding: 4
					color: Theme.text
					text: {
						if (!il.lg || !il.lg.lidRule)
							return "";
						const l = il.lg.live, p = il.info.power;
						const where = (l.LidClosed ? "Lid closed" : "Lid open") + ", " + (l.OnExternalPower ? "on AC" : "on battery")
							+ (l.Docked ? ", docked" : "");
						let river = "";
						if (p.external > 0)
							river = "river's lid.sh turns the internal panel off, no lock (an external screen is on).";
						else if (l.OnExternalPower)
							river = "river's lid.sh locks and turns the panel off.";
						else
							river = "river's lid.sh does nothing; elogind's suspend locks first (before-sleep).";
						return where + ": a close follows " + il.lg.lidRule + " = " + il.lg.lidAction + ", and " + river;
					}
				}
				Rectangle {
					width: parent.width
					height: holdoff.implicitHeight + 16
					radius: 6
					color: Theme.crust
					border.width: 1
					border.color: Theme.peach
					Text {
						id: holdoff
						x: 10
						y: 8
						width: parent.width - 20
						wrapMode: Text.WrapAtWordBoundaryOrAnywhere
						textFormat: Text.StyledText
						text: "<b>HoldoffTimeoutSec = " + (il.lg ? (il.lg.settings.find(r => r.key === "HoldoffTimeoutSec").live || "30s") : "30s")
							+ "</b>: elogind ignores the lid for that long after a resume (or boot). Closing it right after waking does nothing, which looks exactly like a broken lid switch. It isn't."
						color: Theme.peach
						font.family: Theme.fontSans
						font.pixelSize: 13
					}
				}
				Calm {
					text: "A new logind.conf applies at the next boot: restarting elogind under a live session breaks polkit's active-session check."
				}
			}
		}

		// ---- sleep ----
		Column {
			width: parent.width
			spacing: 10
			visible: !!il.sl

			Caption { text: "Sleep" }

			Card {
				Row {
					spacing: 8
					Text {
						anchors.verticalCenter: parent.verticalCenter
						text: "/sys/power/mem_sleep"
						color: Theme.overlay0
						font.family: "monospace"
						font.pixelSize: 12
					}
					Repeater {
						model: il.sl ? il.sl.memSleep : []
						delegate: Rectangle {
							required property string modelData
							readonly property bool cur: il.sl && modelData === il.sl.current
							width: modeText.implicitWidth + 20
							height: 24
							radius: 12
							color: cur ? Theme.peach : Theme.crust
							border.width: 1
							border.color: cur ? Theme.peach : Theme.surface0
							Text {
								id: modeText
								anchors.centerIn: parent
								text: modelData
								color: parent.cur ? Theme.mantle : Theme.text
								font.family: Theme.fontSans
								font.pixelSize: 12
							}
						}
					}
				}
				Calm {
					color: Theme.text
					text: !il.sl ? "" : il.sl.memSleep.indexOf("deep") < 0
						? "The firmware offers only s2idle (no deep / S3), so suspend keeps draining the battery."
						: "deep (S3) is available; the current mode is " + il.sl.current + "."
				}
				Rectangle {
					width: parent.width
					height: drain.implicitHeight + 16
					radius: 6
					color: Theme.crust
					border.width: 1
					border.color: Theme.red
					Text {
						id: drain
						x: 10
						y: 8
						width: parent.width - 20
						wrapMode: Text.WrapAtWordBoundaryOrAnywhere
						text: "Known issue: s2idle on battery runs it flat; at zero the clock resets to 2023 and TLS fails until chrony syncs. Planned fix: suspend, then hibernate after a while."
						color: Theme.red
						font.family: Theme.fontSans
						font.pixelSize: 13
					}
				}
				Calm {
					text: !il.sl ? "" : "Hibernate needs swap ≥ RAM: " + il.gib(il.sl.swap) + " vs " + il.gib(il.sl.ram)
						+ (il.sl.swap >= il.sl.ram ? " (enough)" : " (too small)")
						+ ", and resume= on the kernel command line: " + (il.sl.resume ? "set." : "missing.")
				}
			}
		}
	}
}
