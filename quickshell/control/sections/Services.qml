// Services controls (Control centre, 2026-12-03): the two runit trees.
//   user    ~/.local/sv (runsvdir from river/init): state, pid, uptime, and
//           restart / stop / start / follow the log / open the folder - all
//           plain `sv` on the service dir, shown before it runs.
//   system  /var/service: read-only. supervise/ is root's (mode 700), so the
//           state comes from the runsv tree in /proc (scripts/services-status.py
//           says how, and where it's only a best guess); restarting one needs
//           root: through the Control centre's root helper (pkexec, its
//           sv-restart / sv-status actions, 2026-12-07) when the installed
//           helper has them, else the exact sudo command to copy. Never from
//           here for greetd, dbus, elogind or seatd (the helper refuses too).
// Plus drift between system/services.txt and what is enabled. See docs/services.md.
import qs
import qs.services
import "../widgets"
import Quickshell
import Quickshell.Io
import QtQuick

Flickable {
	id: svc

	readonly property string home: Quickshell.env("HOME")
	readonly property string scripts: Topics.root + "/quickshell/control/scripts"
	// Overridable so tests can point the section at a throwaway runsvdir;
	// unset in the live shell.
	readonly property string userDir: Quickshell.env("CC_SV_DIR") || home + "/.local/sv"
	readonly property string sharedLog: Quickshell.env("CC_SV_LOG") || "/tmp/runsvdir-user.log"

	property var info: null
	property string error: ""
	property string selUser: ""
	property string selSystem: ""
	property string armed: ""          // "<verb>:<name>" waiting for its confirming click
	property string lastCommand: ""
	property string lastResult: ""
	property string lastName: ""       // the service the last action was for
	property int lastCode: 0

	readonly property string helper: "/usr/local/libexec/control-centre-helper"
	property bool helperSv: false      // the installed helper knows sv-restart / sv-status

	// Asks the window to open another topic (ControlCentre.qml connects it).
	signal openTopic(string id, var arg)

	readonly property var users: info ? info.user.services : []
	readonly property var systems: info ? info.system.services : []
	readonly property bool twoColumns: width >= 900

	contentHeight: body.implicitHeight + 24
	clip: true
	boundsBehavior: Flickable.StopAtBounds

	function tilde(p: string): string {
		return p.startsWith(home) ? "~" + p.slice(home.length) : p;
	}

	function age(s: int): string {
		if (s < 0)
			return "—";
		if (s < 60)
			return s + " s";
		if (s < 3600)
			return Math.floor(s / 60) + " min";
		if (s < 86400)
			return Math.floor(s / 3600) + " h " + Math.floor(s % 3600 / 60) + " min";
		return Math.floor(s / 86400) + " d " + Math.floor(s % 86400 / 3600) + " h";
	}

	function stateColor(st: string): color {
		return st === "run" ? Theme.green
			: (st === "restarting" || st === "finish") ? Theme.yellow
			: st === "down" ? Theme.red : Theme.overlay0;
	}

	function refresh() {
		if (!reader.running)
			reader.running = true;
	}

	function act(verb: string, s: var) {
		armed = "";
		lastName = s.name;
		lastCommand = "sv " + verb + " " + tilde(s.dir);
		lastResult = "running…";
		job.exec(["sh", "-c", 'sv "$1" "$2" 2>&1', "sh", verb, s.dir]);
	}

	// A system service, as root: pkexec runs the helper, polkit asks for the
	// password (kept a few minutes). lastName gets a "sys:" prefix so the
	// result shows under the system row, not a user row of the same name.
	function actSystem(verb: string, s: var) {
		armed = "";
		lastName = "sys:" + s.name;
		lastCommand = "pkexec " + helper + " " + verb + " " + s.name;
		lastResult = "waiting for the password dialog…";
		job.exec(["sh", "-c", 'pkexec "$1" "$2" "$3" 2>&1', "sh", helper, verb, s.name]);
	}

	// Stop and restart take two clicks: the first arms the button for 4 s.
	function confirmOr(verb: string, s: var) {
		if (armed === verb + ":" + s.name)
			act(verb, s);
		else {
			armed = verb + ":" + s.name;
			disarm.restart();
		}
	}

	function follow(args: var) {
		Quickshell.execDetached([scripts + "/login-logs-follow.sh"].concat(args));
	}

	function openPath(p: string) {
		Quickshell.execDetached([Topics.root + "/quickshell/control/open-path.sh", p]);
	}

	// Does the installed helper have the sv actions? (Older installs don't:
	// then restart stays a command to copy.)
	Process {
		running: true
		command: ["grep", "-q", "^sv-restart)", svc.helper]
		onExited: code => svc.helperSv = code === 0
	}

	Timer {
		id: disarm
		interval: 4000
		onTriggered: svc.armed = ""
	}

	// Uptimes and states move on their own; only while this section is shown.
	Timer {
		interval: 10000
		running: true
		repeat: true
		onTriggered: svc.refresh()
	}

	Connections {
		target: Topics
		function onReloadsChanged() { svc.refresh(); }
	}

	Process {
		id: reader
		running: true
		command: ["python3", "-I", svc.scripts + "/services-status.py",
			"--user-dir", svc.userDir, "--shared-log", svc.sharedLog]
		stdout: StdioCollector {
			onStreamFinished: {
				if (text.trim() === "")
					return;
				try {
					svc.info = JSON.parse(text);
					svc.error = "";
				} catch (e) {
					svc.error = "services-status.py gave unreadable output";
				}
			}
		}
		stderr: StdioCollector {
			id: readerErr
		}
		onExited: code => {
			if (code !== 0)
				svc.error = "services-status.py failed (exit " + code + "): "
					+ readerErr.text.trim().split("\n").pop()
					+ "  -  run it by hand: python3 -I " + svc.tilde(svc.scripts) + "/services-status.py";
		}
	}

	// The one sv action at a time; its output (sv's "ok: run: ..." line) is shown.
	Process {
		id: job
		stdout: StdioCollector {
			onStreamFinished: svc.lastResult = text.trim() || (svc.lastCode === 0 ? "done" : "failed")
		}
		onExited: code => {
			svc.lastCode = code;
			// pkexec: 126 = dialog dismissed / not authorised, 127 = not authorised
			if (svc.lastName.startsWith("sys:") && (code === 126 || code === 127))
				svc.lastResult = "cancelled";
			else if (code !== 0 && (svc.lastResult === "running…" || svc.lastResult.startsWith("waiting")))
				svc.lastResult = "failed (exit " + code + ")";
			svc.refresh();
		}
	}

	component Command: Text {
		color: Theme.overlay0
		font.family: "monospace"
		font.pixelSize: 11
		wrapMode: Text.WrapAnywhere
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

	component Dot: Rectangle {
		property string st
		width: 9
		height: 9
		radius: 4.5
		color: svc.stateColor(st)
	}

	// A command to copy (root actions this app may not run): click = wl-copy.
	component CopyRow: Rectangle {
		id: cr
		property string cmd
		property bool copied: false
		width: parent.width
		height: 30
		radius: 6
		color: cma.containsMouse ? Theme.surface0 : Theme.crust
		Text {
			anchors.left: parent.left
			anchors.leftMargin: 10
			anchors.verticalCenter: parent.verticalCenter
			text: "$ " + cr.cmd
			color: Theme.text
			font.family: "monospace"
			font.pixelSize: 12
		}
		Text {
			anchors.right: parent.right
			anchors.rightMargin: 10
			anchors.verticalCenter: parent.verticalCenter
			text: cr.copied ? "copied" : "click to copy"
			color: cr.copied ? Theme.green : Theme.overlay0
			font.family: Theme.fontSans
			font.pixelSize: 11
		}
		MouseArea {
			id: cma
			anchors.fill: parent
			hoverEnabled: true
			cursorShape: Qt.PointingHandCursor
			onClicked: {
				Quickshell.execDetached(["wl-copy", cr.cmd]);
				cr.copied = true;
				uncopy.restart();
			}
		}
		Timer {
			id: uncopy
			interval: 1500
			onTriggered: cr.copied = false
		}
	}

	component Calm: Text {
		width: parent.width
		wrapMode: Text.WrapAtWordBoundaryOrAnywhere
		color: Theme.overlay0
		font.family: Theme.fontSans
		font.pixelSize: 13
		font.italic: true
	}

	Column {
		id: body
		width: svc.width
		spacing: 28

		// ---- summary ----
		Column {
			width: parent.width
			spacing: 10

			Row {
				spacing: 12
				Caption {
					anchors.verticalCenter: parent.verticalCenter
					text: "Supervision"
				}
				Small {
					text: reader.running ? "reading…" : "Refresh"
					enabled: !reader.running
					onClicked: svc.refresh()
				}
			}

			Calm {
				visible: svc.error !== ""
				text: svc.error
				color: Theme.yellow
				font.italic: false
			}
			Calm {
				visible: !svc.info && svc.error === ""
				text: "reading runit state…"
			}

			Flow {
				visible: !!svc.info
				width: parent.width
				spacing: 10
				Stat {
					label: "User services"
					value: svc.users.filter(s => s.state === "run").length + " / " + svc.users.length + " up"
					valueColor: svc.users.every(s => s.state === "run" || s.normallyDown) ? Theme.text : Theme.yellow
				}
				Stat {
					label: "System services"
					value: svc.systems.filter(s => s.state === "run").length + " / " + svc.systems.length + " up"
					valueColor: svc.systems.every(s => s.state === "run" || s.normallyDown) ? Theme.text : Theme.yellow
				}
				Stat {
					label: "User runsvdir"
					value: svc.info && svc.info.user.runsvdir.pid ? "up " + svc.age(svc.info.user.runsvdir.since) : "not running"
					valueColor: svc.info && svc.info.user.runsvdir.pid ? Theme.text : Theme.red
				}
			}
			Command {
				visible: !!svc.info
				width: parent.width
				text: svc.info ? "runsvdir " + svc.tilde(svc.userDir) + "   (pid " + svc.info.user.runsvdir.pid
					+ ", from river/init)  ·  all output → " + svc.sharedLog : ""
			}
		}

		Grid {
			id: lists
			width: parent.width
			columns: svc.twoColumns ? 2 : 1
			columnSpacing: 24
			rowSpacing: 28
			readonly property real colWidth: svc.twoColumns ? (width - columnSpacing) / 2 : width

			// ---- user services ----
			Column {
				width: lists.colWidth
				spacing: 4

				Caption {
					width: parent.width
					elide: Text.ElideMiddle
					text: "User services  ·  " + svc.tilde(svc.userDir)
					bottomPadding: 6
				}
				Calm {
					visible: !!svc.info && svc.info.user.error !== ""
					text: svc.info ? svc.info.user.error : ""
				}

				Repeater {
					model: svc.users

					delegate: Rectangle {
						id: urow
						required property var modelData
						readonly property bool open: svc.selUser === modelData.name
						readonly property var s: modelData
						width: lists.colWidth
						height: ucol.implicitHeight + 14
						radius: 6
						color: open ? Theme.mantle : (uhover.containsMouse ? Theme.crust : "transparent")
						border.width: open ? 1 : 0
						border.color: Theme.surface0

						MouseArea {
							id: uhover
							anchors.fill: parent
							hoverEnabled: true
							cursorShape: Qt.PointingHandCursor
							onClicked: svc.selUser = urow.open ? "" : urow.s.name
						}

						Column {
							id: ucol
							x: 12
							y: 7
							width: parent.width - 24
							spacing: 8

							Row {
								spacing: 10
								Dot {
									st: urow.s.state
									anchors.verticalCenter: parent.verticalCenter
								}
								Text {
									width: 150
									text: urow.s.name
									color: Theme.text
									elide: Text.ElideRight
									font.family: Theme.fontSans
									font.pixelSize: 14
								}
								Text {
									anchors.verticalCenter: parent.verticalCenter
									text: urow.s.state + (urow.s.state === "run" ? "  ·  " + svc.age(urow.s.since)
										: urow.s.since >= 0 ? " for " + svc.age(urow.s.since) : "")
										+ (urow.s.normallyDown ? "  ·  normally down" : "")
										+ (urow.s.hasLog ? "  ·  own log" : "")
									color: urow.s.state === "run" ? Theme.subtext0 : svc.stateColor(urow.s.state)
									font.family: Theme.fontSans
									font.pixelSize: 12
								}
							}

							Column {
								visible: urow.open
								width: parent.width
								spacing: 8

								Command {
									width: parent.width
									text: (urow.s.pid ? "pid " + urow.s.pid + "   " : "")
										+ "run: " + svc.tilde(urow.s.dir) + "/run\nlog: " + svc.tilde(urow.s.log)
										+ (urow.s.hasLog ? "" : "  (shared by every user service, lines untagged)")
								}
								Flow {
									width: parent.width
									spacing: 6
									Small {
										text: svc.armed === "restart:" + urow.s.name ? "Confirm restart" : "Restart"
										active: svc.armed === "restart:" + urow.s.name
										enabled: !job.running
										onClicked: svc.confirmOr("restart", urow.s)
									}
									Small {
										readonly property bool up: urow.s.state === "run" || urow.s.state === "finish"
										text: up ? (svc.armed === "stop:" + urow.s.name ? "Confirm stop" : "Stop") : "Start"
										active: svc.armed === "stop:" + urow.s.name
										enabled: !job.running
										onClicked: up ? svc.confirmOr("stop", urow.s) : svc.act("start", urow.s)
									}
									Small {
										text: "Follow log"
										onClicked: svc.follow([urow.s.log])
									}
									Small {
										text: "In Login & logs"
										onClicked: svc.openTopic("login-logs", { path: urow.s.log })
									}
									Small {
										text: "Open folder"
										onClicked: svc.openPath(urow.s.dir)
									}
								}
								// The Control centre lives inside this one: say so before it goes.
								Text {
									visible: urow.s.name === "quickshell"
									width: parent.width
									wrapMode: Text.WrapAtWordBoundaryOrAnywhere
									text: "This window runs inside Quickshell: restarting or stopping it closes the Control centre (and the OSD) too."
									color: Theme.peach
									font.family: Theme.fontSans
									font.pixelSize: 12
								}
								// The last action on this service: its command and sv's answer.
								Column {
									visible: svc.lastName === urow.s.name && svc.lastCommand !== "" && !svc.armed.endsWith(":" + urow.s.name)
									width: parent.width
									spacing: 2
									Command {
										width: parent.width
										text: svc.lastCommand
									}
									Text {
										width: parent.width
										wrapMode: Text.WrapAnywhere
										text: svc.lastResult
										color: svc.lastResult.startsWith("ok:") ? Theme.green
											: (svc.lastResult === "running…" ? Theme.subtext0 : Theme.yellow)
										font.family: "monospace"
										font.pixelSize: 11
									}
								}
								Command {
									visible: svc.armed.endsWith(":" + urow.s.name)
									width: parent.width
									text: "click again to run: sv " + svc.armed.split(":")[0] + " " + svc.tilde(urow.s.dir)
									color: Theme.peach
								}
							}
						}
					}
				}
			}

			// ---- system services ----
			Column {
				width: lists.colWidth
				spacing: 4

				Caption {
					text: "System services  ·  /var/service  ·  " + (svc.helperSv ? "restart as root" : "read-only")
					bottomPadding: 6
				}
				Calm {
					visible: !!svc.info && svc.info.system.error !== ""
					text: svc.info ? svc.info.system.error : ""
				}

				Repeater {
					model: svc.systems

					delegate: Rectangle {
						id: srow
						required property var modelData
						readonly property bool open: svc.selSystem === modelData.name
						readonly property var s: modelData
						// Restarting these takes the session down with it.
						readonly property string danger: s.name === "greetd" ? "greetd owns this login: restarting it logs you out."
							: (s.name === "dbus" || s.name === "elogind" || s.name === "seatd")
								? "The session's seat / system bus: restarting it can end or break this session." : ""
						width: lists.colWidth
						height: scol.implicitHeight + 14
						radius: 6
						color: open ? Theme.mantle : (shover.containsMouse ? Theme.crust : "transparent")
						border.width: open ? 1 : 0
						border.color: Theme.surface0

						MouseArea {
							id: shover
							anchors.fill: parent
							hoverEnabled: true
							cursorShape: Qt.PointingHandCursor
							onClicked: svc.selSystem = srow.open ? "" : srow.s.name
						}

						Column {
							id: scol
							x: 12
							y: 7
							width: parent.width - 24
							spacing: 8

							Row {
								spacing: 10
								Dot {
									st: srow.s.state
									anchors.verticalCenter: parent.verticalCenter
								}
								Text {
									width: 150
									text: srow.s.name
									color: Theme.text
									elide: Text.ElideRight
									font.family: Theme.fontSans
									font.pixelSize: 14
								}
								Text {
									anchors.verticalCenter: parent.verticalCenter
									text: srow.s.state + (srow.s.state === "run" ? "  ·  " + svc.age(srow.s.since) + "  ·  " + srow.s.user : "")
										+ (srow.s.outside ? "  ·  running outside runit" : "")
										+ (srow.s.normallyDown ? "  ·  normally down" : "")
									color: srow.s.state === "run" ? Theme.subtext0 : svc.stateColor(srow.s.state)
									font.family: Theme.fontSans
									font.pixelSize: 12
								}
							}

							Column {
								visible: srow.open
								width: parent.width
								spacing: 8

								Command {
									width: parent.width
									text: (srow.s.pid ? "pid " + srow.s.pid + "  " + srow.s.cmd + "\n" : "")
										+ (srow.s.outside ? "outside runit: pid " + srow.s.outside + "  " + srow.s.outsideCmd
											+ "  (" + srow.s.user + ", up " + svc.age(srow.s.since) + ")\n" : "")
										+ "service: " + srow.s.target
										+ (srow.s.changed >= 0 ? "   ·   last state change " + svc.age(srow.s.changed) + " ago" : "")
										+ "\nlog: " + (srow.s.logger ? srow.s.logger + "  →  /var/log/socklog/" : "no log/ service")
								}
								Text {
									visible: srow.s.state === "restarting"
									width: parent.width
									wrapMode: Text.WrapAtWordBoundaryOrAnywhere
									text: srow.s.outside
										? "runsv keeps starting it and it keeps exiting: another copy already runs outside runit (pid " + srow.s.outside + ")."
										: "runsv (re)started it in the last few seconds; if this stays, its run script keeps exiting."
									color: Theme.yellow
									font.family: Theme.fontSans
									font.pixelSize: 12
								}
								Flow {
									width: parent.width
									spacing: 6
									Small {
										text: "Follow log"
										// vlogger -t NAME: lines tagged "NAME:" / "NAME[pid]:"; auth
										// messages (logins, elogind) only reach secure/.
										onClicked: svc.follow(["--grep", "(^| )" + srow.s.name + "(\\[[0-9]+\\])?:",
											"/var/log/socklog/everything/current", "/var/log/socklog/secure/current"])
									}
									Small {
										text: "In Login & logs"
										// vlogger -t NAME tags its lines "NAME:" / "NAME[pid]:"
										onClicked: svc.openTopic("login-logs", { path: "/var/log/socklog/everything/current",
											grep: "(^| )" + srow.s.name + "(\\[[0-9]+\\])?:", label: srow.s.name })
									}
									Small {
										text: "Open folder"
										onClicked: svc.openPath(srow.s.target)
									}
								}
								// Root actions through the helper (two clicks for restart).
								Flow {
									visible: svc.helperSv
									width: parent.width
									spacing: 6
									Small {
										visible: srow.danger === ""
										text: svc.armed === "sv-restart:" + srow.s.name ? "Confirm restart (root)" : "Restart (root)"
										active: svc.armed === "sv-restart:" + srow.s.name
										enabled: !job.running
										onClicked: {
											if (svc.armed === "sv-restart:" + srow.s.name)
												svc.actSystem("sv-restart", srow.s);
											else {
												svc.armed = "sv-restart:" + srow.s.name;
												disarm.restart();
											}
										}
									}
									Small {
										text: "sv status (root)"
										enabled: !job.running
										onClicked: svc.actSystem("sv-status", srow.s)
									}
								}
								Command {
									visible: svc.armed === "sv-restart:" + srow.s.name
									width: parent.width
									text: "click again to run: pkexec " + svc.helper + " sv-restart " + srow.s.name
									color: Theme.peach
								}
								Column {
									visible: svc.lastName === "sys:" + srow.s.name && svc.lastCommand !== "" && svc.armed !== "sv-restart:" + srow.s.name
									width: parent.width
									spacing: 2
									Command {
										width: parent.width
										text: svc.lastCommand
									}
									Text {
										width: parent.width
										wrapMode: Text.WrapAnywhere
										text: svc.lastResult
										color: svc.lastResult.startsWith("ok:") || svc.lastResult.startsWith("run:") ? Theme.green
											: (svc.lastResult.startsWith("waiting") ? Theme.subtext0 : Theme.yellow)
										font.family: "monospace"
										font.pixelSize: 11
									}
								}
								Caption {
									visible: !svc.helperSv || srow.danger !== ""
									text: srow.danger !== "" ? "Not from here: if you must, from a terminal" : "Restart needs root: copy and run it in a terminal"
								}
								CopyRow {
									visible: !svc.helperSv || srow.danger !== ""
									cmd: "sudo sv restart " + srow.s.name
								}
								Command {
									visible: !svc.helperSv && srow.danger === ""
									width: parent.width
									text: "to restart from here, install the updated root helper: ~/.config/system/install.sh usr/local/libexec/control-centre-helper"
								}
								Text {
									visible: srow.danger !== ""
									width: parent.width
									wrapMode: Text.WrapAtWordBoundaryOrAnywhere
									text: srow.danger
									color: Theme.peach
									font.family: Theme.fontSans
									font.pixelSize: 12
								}
							}
						}
					}
				}

				Command {
					visible: svc.systems.length > 0
					width: parent.width
					topPadding: 6
					text: "state from the runsv tree in /proc (sv status needs root here): best-effort"
				}
			}
		}

		// ---- drift: system/services.txt vs /var/service ----
		Column {
			visible: !!svc.info
			width: parent.width
			spacing: 8

			readonly property var d: svc.info ? svc.info.system.drift : null

			Caption { text: "Enabled vs system/services.txt" }
			Text {
				visible: !!parent.d && parent.d.ok
				width: parent.width
				wrapMode: Text.WrapAtWordBoundaryOrAnywhere
				text: !parent.d ? "" : (parent.d.notListed.length === 0 && parent.d.notEnabled.length === 0)
					? "In sync: the list matches /var/service."
					: (parent.d.notListed.length ? "Enabled but not in the list: " + parent.d.notListed.join(", ") + ".  " : "")
						+ (parent.d.notEnabled.length ? "Listed but not enabled: " + parent.d.notEnabled.join(", ") + "." : "")
				color: !parent.d || (parent.d.notListed.length === 0 && parent.d.notEnabled.length === 0) ? Theme.subtext0 : Theme.yellow
				font.family: Theme.fontSans
				font.pixelSize: 13
			}
			Calm {
				visible: !!parent.d && !parent.d.ok
				text: parent.d ? "Can't read " + svc.tilde(parent.d.listFile) : ""
			}
			Command {
				width: parent.width
				text: "the list is written by update-lists.sh (ls /var/service); re-run it, then commit:"
			}
			CopyRow { cmd: "~/.config/system/update-lists.sh" }
		}
	}
}
