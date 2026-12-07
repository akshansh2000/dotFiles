// Packages & system files (Control centre, 2026-12-03): system/packages.txt
// vs what's really installed, pending updates, and
// every staged system/ file vs its live copy in /, plus /etc files the rice
// changed that aren't staged. READ-ONLY: every fix is shown as a command to
// copy (click it); the one button that can change anything opens
// system/install.sh in a terminal, which still shows the diff and asks y/N +
// sudo. The parsing is scripts/packages-state.py. See docs/packages.md.
import qs
import qs.services
import "../widgets"
import Quickshell
import Quickshell.Io
import QtQuick

Flickable {
	id: pk

	readonly property string home: Quickshell.env("HOME")
	// CC_SYSTEM_DIR: a dev/test hook only (point it at a copy of system/ to
	// see "differs" rows without touching the repo).
	readonly property string systemDir: Quickshell.env("CC_SYSTEM_DIR") || Topics.root + "/system"
	readonly property string script: Topics.root + "/quickshell/control/scripts/packages-state.py"
	// Commands are shown with ~ so they're short and copy-paste anywhere.
	readonly property string sysShown: systemDir.startsWith(home + "/") ? "~" + systemDir.slice(home.length) : systemDir

	property var pkg: null          // packages-state.py packages
	property var fil: null          // packages-state.py files
	property string pkgError: ""
	property string filError: ""
	property bool showUpdates: false
	property string diffRel: ""     // the staged file whose diff is open
	property var diffLines: []
	property int diffMore: 0

	contentWidth: width
	contentHeight: col.implicitHeight + 24
	clip: true
	boundsBehavior: Flickable.StopAtBounds

	function refresh() {
		pkgProc.running = true;
		filProc.running = true;
	}

	function fmtBytes(b: real): string {
		if (b >= 1e9) return (b / 1e9).toFixed(1) + " GB";
		if (b >= 1e6) return Math.round(b / 1e6) + " MB";
		return Math.round(b / 1e3) + " kB";
	}

	function fmtTime(t: real): string {
		return Qt.formatDateTime(new Date(t * 1000), "d MMM HH:mm");
	}

	function statusColor(s: string): color {
		return s === "same" ? Theme.green : s === "differs" ? Theme.peach
			: s === "missing" ? Theme.red : Theme.overlay0;
	}

	function openPath(p: string) {
		Quickshell.execDetached([Topics.root + "/quickshell/control/open-path.sh", p]);
	}

	// install.sh in a terminal: it shows the diff (with sudo if needed), asks
	// y/N, then sudo-installs. The window stays until Enter so the result
	// can be read. Then press Refresh here.
	function reviewInstall(rel: string) {
		Quickshell.execDetached(["foot", home + "/.config/river/term.sh", "sh", "-c",
			'"$0" "$1"; printf "\\n[Enter] closes this window "; read _',
			systemDir + "/install.sh", rel]);
	}

	function showDiff(r: var) {
		if (diffRel === r.rel) {
			diffRel = "";
			return;
		}
		diffRel = r.rel;
		diffLines = [];
		diffMore = 0;
		diffProc.command = ["diff", "-u", "--label", r.live, "--label", "system/" + r.rel, r.live, r.staged];
		diffProc.running = true;
	}

	// The stage command for a live /etc file: copy it into system/ (then commit).
	function stageCmd(path: string, exec: bool): string {
		return "install -D -m " + (exec ? "755" : "644") + " " + path + " " + sysShown + path;
	}

	Component.onCompleted: refresh()

	// `r` (Topics reload) re-reads everything here too.
	Connections {
		target: Topics
		function onReloadsChanged() { pk.refresh(); }
	}

	Process {
		id: pkgProc
		command: ["python3", "-I", pk.script, "packages", "--system", pk.systemDir]
		stdout: StdioCollector {
			onStreamFinished: {
				try {
					pk.pkg = JSON.parse(text);
					pk.pkgError = "";
				} catch (e) {
					pk.pkgError = "packages-state.py gave no usable output";
				}
			}
		}
		stderr: StdioCollector {
			onStreamFinished: if (text.trim() !== "") pk.pkgError = text.trim().split("\n").pop()
		}
	}

	Process {
		id: filProc
		command: ["python3", "-I", pk.script, "files", "--system", pk.systemDir]
		stdout: StdioCollector {
			onStreamFinished: {
				try {
					pk.fil = JSON.parse(text);
					pk.filError = "";
				} catch (e) {
					pk.filError = "packages-state.py gave no usable output";
				}
			}
		}
		stderr: StdioCollector {
			onStreamFinished: if (text.trim() !== "") pk.filError = text.trim().split("\n").pop()
		}
	}

	Process {
		id: diffProc
		stdout: StdioCollector {
			onStreamFinished: {
				const lines = text.replace(/\n$/, "").split("\n");
				// A long diff would build hundreds of Text items; the terminal has the rest.
				pk.diffMore = Math.max(0, lines.length - 300);
				pk.diffLines = lines.slice(0, 300);
			}
		}
		// diff exits 1 when the files differ: that's the normal case here.
		onExited: code => {
			if (code > 1)
				pk.diffLines = ["diff failed (exit " + code + "): is the live file readable?"];
		}
	}

	// ---------------------------------------------------------------- pieces

	component Stat: Rectangle {
		property string label
		property string value
		width: 130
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
				color: Theme.text
				font.family: Theme.fontSans
				font.pixelSize: 17
			}
		}
	}

	// A command to copy (never run): click = wl-copy, like the docs panel.
	component CmdRow: Rectangle {
		id: cm
		property string cmdText
		property bool copied: false
		width: parent ? parent.width : 300
		height: cmd.implicitHeight + 12
		radius: 5
		color: copyArea.containsMouse ? Theme.surface0 : Theme.crust
		Text {
			id: cmd
			x: 10
			y: 6
			width: cm.width - 64
			text: "$ " + cm.cmdText
			wrapMode: Text.WrapAnywhere
			color: Theme.subtext0
			font.family: "monospace"
			font.pixelSize: 11
		}
		Text {
			anchors.right: parent.right
			anchors.rightMargin: 8
			anchors.top: parent.top
			anchors.topMargin: 6
			text: cm.copied ? "copied" : String.fromCodePoint(0xF018F)   // content-copy
			color: cm.copied ? Theme.green : Theme.overlay0
			font.family: cm.copied ? Theme.fontSans : Theme.fontIcons
			font.pixelSize: 12
		}
		MouseArea {
			id: copyArea
			anchors.fill: parent
			hoverEnabled: true
			cursorShape: Qt.PointingHandCursor
			onClicked: {
				Quickshell.execDetached(["wl-copy", "--", cm.cmdText]);
				cm.copied = true;
				reset.restart();
			}
		}
		Timer {
			id: reset
			interval: 1500
			onTriggered: cm.copied = false
		}
	}

	component Line: Text {
		width: parent ? parent.width : 300
		wrapMode: Text.WrapAtWordBoundaryOrAnywhere
		color: Theme.text
		font.family: Theme.fontSans
		font.pixelSize: 13
	}

	component Hint: Text {
		width: parent ? parent.width : 300
		wrapMode: Text.WrapAtWordBoundaryOrAnywhere
		color: Theme.overlay0
		font.family: Theme.fontSans
		font.pixelSize: 12
	}

	component Sub: Text {
		color: Theme.subtext0
		font.family: Theme.fontSans
		font.pixelSize: 13
		font.bold: true
		topPadding: 4
	}

	// Copies `copyText` (a command) on click; for one-line rows where a whole CmdRow is too much.
	component CopyIcon: Text {
		id: ci
		property string copyText
		property bool copied: false
		text: copied ? "copied" : String.fromCodePoint(0xF018F)   // content-copy
		color: copied ? Theme.green : ciArea.containsMouse ? Theme.mauve : Theme.overlay0
		font.family: copied ? Theme.fontSans : Theme.fontIcons
		font.pixelSize: 12
		MouseArea {
			id: ciArea
			anchors.fill: parent
			anchors.margins: -4
			hoverEnabled: true
			cursorShape: Qt.PointingHandCursor
			onClicked: {
				Quickshell.execDetached(["wl-copy", "--", ci.copyText]);
				ci.copied = true;
				ciReset.restart();
			}
		}
		Timer {
			id: ciReset
			interval: 1500
			onTriggered: ci.copied = false
		}
	}

	// A package name; `picked` marks the one a command below is filled in with.
	component Chip: Rectangle {
		id: ch
		property string text
		property bool picked: false
		signal clicked()
		width: chipText.implicitWidth + 16
		height: 24
		radius: 4
		color: chipArea.containsMouse ? Theme.surface0 : Theme.crust
		border.width: 1
		border.color: ch.picked ? Theme.mauve : Theme.surface0
		Text {
			id: chipText
			anchors.centerIn: parent
			text: ch.text
			color: Theme.text
			font.family: "monospace"
			font.pixelSize: 12
		}
		MouseArea {
			id: chipArea
			anchors.fill: parent
			hoverEnabled: true
			cursorShape: Qt.PointingHandCursor
			onClicked: ch.clicked()
		}
	}

	// A path that opens like a file chip does (folder -> yazi, file -> nvim / sudoedit).
	component PathLink: Text {
		id: pl
		property string target
		color: plArea.containsMouse ? Theme.mauve : Theme.text
		font.underline: plArea.containsMouse
		font.family: "monospace"
		font.pixelSize: 13
		MouseArea {
			id: plArea
			anchors.fill: parent
			hoverEnabled: true
			cursorShape: Qt.PointingHandCursor
			onClicked: pk.openPath(pl.target)
		}
	}

	// ---------------------------------------------------------------- layout

	Column {
		id: col
		width: pk.width - 14       // room for the scroll indicator
		spacing: 28

		Row {
			spacing: 14
			MochaButton {
				text: "Refresh"
				enabled: !pkgProc.running && !filProc.running
				onClicked: pk.refresh()
			}
			Text {
				anchors.verticalCenter: parent.verticalCenter
				text: (pkgProc.running || filProc.running) ? "working…"
					: pk.pkg ? "read " + Qt.formatDateTime(new Date(pk.pkg.generated * 1000), "HH:mm:ss") : ""
				color: Theme.overlay0
				font.family: Theme.fontSans
				font.pixelSize: 12
			}
		}

		// ---- packages ----
		Column {
			width: parent.width
			spacing: 10

			Caption { text: "Packages" }

			Line {
				visible: pk.pkgError !== "" && !pk.pkg
				color: Theme.yellow
				text: "Couldn't read the package state: " + pk.pkgError
			}
			Line {
				visible: !pk.pkg && pk.pkgError === ""
				color: Theme.overlay0
				text: "working…"
			}
			Repeater {
				model: pk.pkg ? pk.pkg.errors : []
				delegate: Line {
					required property string modelData
					color: Theme.yellow
					text: modelData
				}
			}

			Flow {
				visible: !!pk.pkg
				width: parent.width
				spacing: 10
				Stat { label: "Explicit"; value: pk.pkg && pk.pkg.manualCount >= 0 ? pk.pkg.manualCount : "—" }
				Stat { label: "packages.txt"; value: pk.pkg && pk.pkg.listedCount >= 0 ? pk.pkg.listedCount : "—" }
				Stat { label: "Installed"; value: pk.pkg && pk.pkg.installedCount >= 0 ? pk.pkg.installedCount : "—" }
				Stat { label: "Updates"; value: pk.pkg && pk.pkg.updates.error === "" ? pk.pkg.updates.items.length : "—" }
			}
			Hint {
				visible: !!pk.pkg
				font.family: "monospace"
				font.pixelSize: 11
				text: "explicit = xbps-query -m · installed = xbps-query -l (with dependencies) · list = " + pk.sysShown + "/packages.txt"
			}
		}

		// ---- drift ----
		Column {
			id: drift
			readonly property var notListed: pk.pkg ? pk.pkg.notListed : []
			readonly property var notInstalled: pk.pkg ? pk.pkg.notInstalled : []
			readonly property bool any: notListed.length + notInstalled.length > 0
			property string picked: ""      // the package the remove command is for
			visible: !!pk.pkg && pk.pkg.listedCount >= 0 && pk.pkg.manualCount >= 0
			width: parent.width
			spacing: 10

			// services.txt vs /var/service is shown in Services (2026-12-07).
			Caption { text: "Drift: packages.txt vs this system" }

			Line {
				visible: !drift.any
				color: Theme.green
				text: "●  In sync: packages.txt matches what's installed."
			}

			Sub {
				visible: drift.notListed.length > 0
				text: "Installed, not in packages.txt (" + drift.notListed.length + ")"
			}
			Flow {
				visible: drift.notListed.length > 0
				width: parent.width
				spacing: 6
				Repeater {
					model: drift.notListed
					delegate: Chip {
						required property string modelData
						text: modelData
						picked: drift.picked === modelData
						onClicked: drift.picked = modelData
					}
				}
			}
			Hint {
				visible: drift.notListed.length > 0
				text: "To remove one, pick it (-R also removes the dependencies nothing else needs):"
			}
			CmdRow {
				visible: drift.notListed.length > 0
				cmdText: "sudo xbps-remove -R " + (drift.picked !== "" && drift.notListed.indexOf(drift.picked) >= 0
					? drift.picked : drift.notListed[0] || "")
			}

			Sub {
				visible: drift.notInstalled.length > 0
				text: "In packages.txt, not installed (" + drift.notInstalled.length + ")"
			}
			Flow {
				visible: drift.notInstalled.length > 0
				width: parent.width
				spacing: 6
				Repeater {
					model: drift.notInstalled
					delegate: Chip {
						required property string modelData
						text: modelData
					}
				}
			}
			CmdRow {
				visible: drift.notInstalled.length > 0
				cmdText: "sudo xbps-install -S " + drift.notInstalled.join(" ")
			}

			// update-lists.sh re-writes packages.txt (and services.txt) from the system.
			Hint {
				visible: drift.any
				text: "To keep the system as it is instead, re-write the lists from it, then commit:"
			}
			CmdRow {
				visible: drift.any
				cmdText: pk.sysShown + "/update-lists.sh"
			}
		}

		// ---- updates ----
		Column {
			visible: !!pk.pkg
			width: parent.width
			spacing: 10

			Caption { text: "Pending updates" }

			Line {
				visible: !!pk.pkg && pk.pkg.updates.error !== ""
				color: Theme.yellow
				text: pk.pkg ? "xbps-install -nu: " + pk.pkg.updates.error : ""
			}
			Line {
				visible: !!pk.pkg && pk.pkg.updates.error === ""
				text: {
					if (!pk.pkg)
						return "";
					const u = pk.pkg.updates;
					if (u.items.length === 0)
						return "Up to date with the repo index on disk.";
					const up = u.items.filter(i => i.action === "update").length;
					return u.items.length + " pending: " + up + " updates, " + (u.items.length - up)
						+ " new dependencies · " + pk.fmtBytes(u.downloadBytes) + " to download";
				}
			}
			Hint {
				visible: !!pk.pkg && !!pk.pkg.updates.indexTime
				text: pk.pkg && pk.pkg.updates.indexTime
					? "Checked against the repo index from " + pk.fmtTime(pk.pkg.updates.indexTime)
						+ " (xbps-install -nu reads it from disk: no network, no root). -S downloads a fresh one."
					: ""
			}
			CmdRow {
				cmdText: "sudo xbps-install -Su"
			}
			MochaButton {
				visible: !!pk.pkg && pk.pkg.updates.items.length > 0
				text: pk.showUpdates ? "Hide the list" : "Show the list"
				onClicked: pk.showUpdates = !pk.showUpdates
			}
			Rectangle {
				visible: pk.showUpdates && !!pk.pkg && pk.pkg.updates.items.length > 0
				width: parent.width
				height: Math.min(updFlow.implicitHeight + 20, 240)
				radius: 6
				color: Theme.mantle
				Flickable {
					anchors.fill: parent
					anchors.margins: 10
					contentHeight: updFlow.implicitHeight
					clip: true
					boundsBehavior: Flickable.StopAtBounds
					Flow {
						id: updFlow
						width: parent.width
						spacing: 14
						Repeater {
							model: pk.showUpdates && pk.pkg ? pk.pkg.updates.items : []
							delegate: Text {
								required property var modelData
								text: modelData.name + " " + modelData.version + (modelData.action === "update" ? "" : " (new)")
								color: modelData.action === "update" ? Theme.subtext0 : Theme.blue
								font.family: "monospace"
								font.pixelSize: 11
							}
						}
					}
				}
			}
		}

		// ---- staged files ----
		Column {
			width: parent.width
			spacing: 10

			Caption { text: "Staged system files: system/ → /" }

			Line {
				visible: pk.filError !== "" && !pk.fil
				color: Theme.yellow
				text: "Couldn't compare the staged files: " + pk.filError
			}
			Line {
				visible: !pk.fil && pk.filError === ""
				color: Theme.overlay0
				text: "working…"
			}

			Hint {
				visible: !!pk.fil
				text: {
					if (!pk.fil)
						return "";
					const n = s => pk.fil.staged.filter(r => r.status === s).length;
					const bad = pk.fil.staged.filter(r => r.mode !== "" && !r.modeOk).length;
					return pk.fil.staged.length + " staged: " + n("same") + " same · " + n("differs") + " differ · "
						+ n("missing") + " not installed · " + n("unreadable") + " need sudo to compare"
						+ (bad ? " · " + bad + " with the wrong mode" : "")
						+ ". Click a path to edit the repo copy (the source of truth), then install it.";
				}
			}

			Repeater {
				model: pk.fil ? pk.fil.staged : []

				delegate: Column {
					id: srow
					required property var modelData
					readonly property bool modeBad: modelData.mode !== "" && !modelData.modeOk
					width: parent.width
					spacing: 6

					Row {
						spacing: 10
						Text {
							text: "●"
							color: pk.statusColor(srow.modelData.status)
							font.pixelSize: 12
							anchors.verticalCenter: parent.verticalCenter
						}
						PathLink {
							text: srow.modelData.rel
							target: srow.modelData.staged
						}
						Text {
							anchors.verticalCenter: parent.verticalCenter
							text: srow.modelData.status === "unreadable" ? "only root can read the live copy"
								: srow.modelData.status === "missing" ? "not installed"
								: srow.modelData.status
							color: srow.modelData.status === "same" ? Theme.overlay0 : pk.statusColor(srow.modelData.status)
							font.family: Theme.fontSans
							font.pixelSize: 12
						}
						Text {
							visible: srow.modeBad
							anchors.verticalCenter: parent.verticalCenter
							text: "live " + srow.modelData.mode + " " + srow.modelData.owner + ", should be " + srow.modelData.wantMode + " root:root"
							color: Theme.peach
							font.family: Theme.fontSans
							font.pixelSize: 12
						}
					}

					// What to do about it - only for rows that need something.
					Column {
						visible: srow.modelData.status !== "same" || srow.modeBad
						x: 22
						width: parent.width - 22
						spacing: 6

						Row {
							visible: srow.modelData.status !== "same"
							spacing: 8
							MochaButton {
								visible: srow.modelData.status === "differs"
								text: pk.diffRel === srow.modelData.rel ? "Hide diff" : "Show diff"
								onClicked: pk.showDiff(srow.modelData)
							}
							MochaButton {
								text: "Review & install in a terminal"
								onClicked: pk.reviewInstall(srow.modelData.rel)
							}
						}

						Rectangle {
							visible: pk.diffRel === srow.modelData.rel
							width: parent.width
							height: Math.min(diffCol.implicitHeight + 16, 320)
							radius: 6
							color: Theme.crust
							Flickable {
								anchors.fill: parent
								anchors.margins: 8
								contentHeight: diffCol.implicitHeight
								contentWidth: Math.max(width, diffCol.implicitWidth)
								clip: true
								boundsBehavior: Flickable.StopAtBounds
								Column {
									id: diffCol
									Repeater {
										model: pk.diffRel === srow.modelData.rel ? pk.diffLines : []
										delegate: Text {
											required property string modelData
											text: modelData === "" ? " " : modelData
											textFormat: Text.PlainText
											color: modelData.startsWith("+++") || modelData.startsWith("---") ? Theme.overlay0
												: modelData.startsWith("+") ? Theme.green
												: modelData.startsWith("-") ? Theme.red
												: modelData.startsWith("@@") ? Theme.blue : Theme.subtext0
											font.family: "monospace"
											font.pixelSize: 11
										}
									}
									Text {
										visible: pk.diffMore > 0
										text: "… " + pk.diffMore + " more lines: open it in a terminal"
										color: Theme.overlay0
										font.family: Theme.fontSans
										font.pixelSize: 11
									}
								}
							}
						}
						Hint {
							visible: pk.diffRel === srow.modelData.rel
							text: "- live /" + srow.modelData.rel + "   + the staged copy (what installing would write)"
						}

						CmdRow {
							visible: srow.modelData.status === "unreadable"
							cmdText: "sudo diff -u " + srow.modelData.live + " " + pk.sysShown + "/" + srow.modelData.rel
						}
						CmdRow {
							visible: srow.modelData.status === "differs" || srow.modelData.status === "missing"
							cmdText: pk.sysShown + "/install.sh " + srow.modelData.rel
						}
						CmdRow {
							visible: srow.modeBad
							cmdText: "sudo chmod " + srow.modelData.wantMode + " " + srow.modelData.live
								+ " && sudo chown root:root " + srow.modelData.live
						}
					}
				}
			}
		}

		// ---- the reverse question: /etc changes that aren't staged ----
		Column {
			id: rev
			visible: !!pk.fil
			width: parent.width
			spacing: 10

			readonly property var edited: pk.fil ? pk.fil.changed.filter(c => c.status === "modified" && !c.machine) : []
			readonly property var removed: pk.fil ? pk.fil.changed.filter(c => c.status === "missing" && !c.machine) : []
			readonly property var added: pk.fil ? pk.fil.added.filter(a => a.kind === "added" && !a.machine) : []
			readonly property var newDefaults: pk.fil ? pk.fil.added.filter(a => a.kind === "newdefault") : []
			readonly property var machine: pk.fil ? pk.fil.changed.filter(c => c.machine).concat(pk.fil.added.filter(a => a.machine)).map(c => c.path) : []
			readonly property var unreadable: pk.fil ? pk.fil.changed.filter(c => c.status === "unreadable" && !c.machine).map(c => c.path) : []


			Caption { text: "Changed in /etc, not staged" }

			Line {
				visible: !!pk.fil && !pk.fil.pkgdbOk
				color: Theme.yellow
				text: "Couldn't read xbps's file lists in /var/db/xbps, so this part is empty."
			}
			Hint {
				text: "Package files whose contents no longer match the package's sha256 (xbps's own file lists), "
					+ "and files no package owns. Click a path to open it. To track one, copy its stage command (the icon): "
					+ pk.stageCmd("/etc/FILE", false) + ", then commit."
			}

			Sub {
				visible: rev.edited.length > 0
				text: "Edited package files (" + rev.edited.length + ")"
			}
			Repeater {
				model: rev.edited
				delegate: Column {
					id: erow
					required property var modelData
					width: rev.width
					spacing: 4
					Row {
						spacing: 10
						PathLink {
							text: erow.modelData.path
							target: erow.modelData.path
						}
						Text {
							anchors.verticalCenter: parent.verticalCenter
							text: erow.modelData.pkg + (erow.modelData.kind === "file"
								? " · not a config file: the next " + erow.modelData.pkg + " update overwrites it" : "")
							color: erow.modelData.kind === "file" ? Theme.peach : Theme.overlay0
							font.family: Theme.fontSans
							font.pixelSize: 12
						}
						CopyIcon {
							anchors.verticalCenter: parent.verticalCenter
							copyText: pk.stageCmd(erow.modelData.path, erow.modelData.exec)
						}
					}
				}
			}

			Sub {
				visible: rev.added.length > 0
				text: "Not owned by any package (" + rev.added.length + ")"
			}
			Repeater {
				model: rev.added
				delegate: Column {
					id: arow
					required property var modelData
					width: rev.width
					spacing: 4
					Row {
						spacing: 10
						PathLink {
							text: arow.modelData.path
							target: arow.modelData.path
						}
						CopyIcon {
							anchors.verticalCenter: parent.verticalCenter
							copyText: pk.stageCmd(arow.modelData.path, arow.modelData.exec)
						}
					}
				}
			}

			Sub {
				visible: rev.newDefaults.length > 0
				text: "New defaults left by updates (" + rev.newDefaults.length + ")"
			}
			Hint {
				visible: rev.newDefaults.length > 0
				text: "xbps kept your edited file and wrote the package's new version beside it. Merge what matters, then delete the .new file."
			}
			Repeater {
				model: rev.newDefaults
				delegate: Column {
					id: nrow
					required property var modelData
					width: rev.width
					spacing: 4
					PathLink {
						text: nrow.modelData.path
						target: nrow.modelData.path
					}
					CmdRow {
						cmdText: "diff -u " + nrow.modelData.of + " " + nrow.modelData.path
					}
				}
			}

			Sub {
				visible: rev.removed.length > 0
				text: "Package files that are gone (" + rev.removed.length + ")"
			}
			Line {
				visible: rev.removed.length > 0
				font.family: "monospace"
				text: rev.removed.map(c => c.path + "  (" + c.pkg + ")").join("\n")
			}

			Hint {
				visible: rev.machine.length > 0
				text: "Expected machine state, not drift: " + rev.machine.join(", ")
			}
			Hint {
				visible: rev.unreadable.length > 0
				text: "Only root can read (can't tell if changed): " + rev.unreadable.join(", ")
			}
			Hint {
				visible: !!pk.fil && pk.fil.blocked.length > 0
				text: pk.fil ? "Couldn't list (root-only folders): " + pk.fil.blocked.join(", ") : ""
			}
		}
	}

	// A slim scroll indicator (no Qt style).
	Rectangle {
		visible: pk.contentHeight > pk.height
		x: pk.width - 6
		y: pk.contentY + pk.visibleArea.yPosition * pk.height
		width: 4
		height: Math.max(24, pk.visibleArea.heightRatio * pk.height)
		radius: 2
		color: Theme.surface1
	}
}
