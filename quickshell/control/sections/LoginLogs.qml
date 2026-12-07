// Login & logs controls (Control centre, 2026-12-03). The app began because
// the user couldn't remember where the logs were, so this is the map: every
// log scripts/login-logs-list.py finds (socklog, river, user services,
// Quickshell, apps, and the root-only ones), its last 200 lines here with a
// filter, and Follow = a terminal running tail -F (scripts/login-logs-follow.sh).
// Above it, read-only facts about the login itself: greetd's config, the
// session command, the last logins (one river.log header each). See
// docs/login-logs.md.
import qs
import qs.services
import "../widgets"
import Quickshell
import Quickshell.Io
import QtQuick

Item {
	id: ll

	readonly property string home: Quickshell.env("HOME")
	readonly property string scripts: Topics.root + "/quickshell/control/scripts"
	readonly property int lines: 200

	property var info: null
	property string error: ""
	property var selected: null        // the chosen log entry
	// The log group the list shows, one at a time, picked with the pills
	// above it (2026-12-07, user: scrolling through every group was slow).
	// It follows the selected log; a pill only changes what's listed.
	property string group: ""
	onSelectedChanged: if (selected && selected.group)
		group = selected.group
	// Set by the window when another section opens this one with a log in
	// mind (2026-12-07, Services' "In Login & logs"): {path, grep, label}.
	// With grep, the view is that log's lines matching it, rotated files
	// included (like the "greetd sessions" entry), not the last 200 lines
	// filtered: a quiet service may have none among them.
	property var topicArg: null
	property string content: ""        // its last lines, as read
	property string viewCommand: ""
	property bool loading: false
	// The facts card folds to one line when the window is short, so the logs
	// keep the room (the user can unfold it).
	property bool factsOpen: height > 760

	readonly property var flat: {
		const out = [];
		for (const g of (info ? info.groups : []))
			for (const e of g.logs)
				out.push(Object.assign({ group: g.name }, e));
		return out;
	}
	readonly property var groups: info ? info.groups.map(g => ({ name: g.name, count: g.logs.length })) : []
	readonly property var shownLogs: flat.filter(e => e.group === group)
	readonly property var shownLines: {
		const all = content === "" ? [] : content.replace(/\n$/, "").split("\n");
		const f = filterInput.text.toLowerCase();
		return f === "" ? all : all.filter(l => l.toLowerCase().includes(f));
	}


	function tilde(p: string): string {
		return p.startsWith(home) ? "~" + p.slice(home.length) : p;
	}

	function size(b: int): string {
		if (b < 0)
			return "—";
		if (b < 1024)
			return b + " B";
		if (b < 1048576)
			return (b / 1024).toFixed(b < 10240 ? 1 : 0) + " KB";
		return (b / 1048576).toFixed(1) + " MB";
	}

	function ago(t: int): string {
		if (t <= 0)
			return "—";
		const s = Math.max(0, Math.floor(Date.now() / 1000) - t);
		if (s < 60)
			return s + " s ago";
		if (s < 3600)
			return Math.floor(s / 60) + " min ago";
		if (s < 86400)
			return Math.floor(s / 3600) + " h ago";
		return Math.floor(s / 86400) + " d ago";
	}

	function dirOf(p: string): string {
		return p.replace(/\/[^\/]*\/?$/, "") || "/";
	}

	function refresh() {
		if (!lister.running)
			lister.running = true;
	}

	function pick(e: var) {
		selected = e;
		content = "";
		load();
	}

	function load() {
		const e = selected;
		if (!e || !e.readable || e.kind === "dir") {
			viewCommand = "";
			return;
		}
		let cmd;
		if (e.kind === "qslog") {
			cmd = ["quickshell", "log", "--no-color", "--log-times", "-t", String(lines), "--", e.path];
			viewCommand = "quickshell log --no-color --log-times -t " + lines + " " + tilde(e.path);
		} else if (e.filter !== "" && e.history) {
			// current plus svlogd's rotated files, oldest first (tai64n names
			// sort by time). Arguments, never spliced into the script text.
			const d = dirOf(e.path);
			cmd = ["sh", "-c", 'cd "$1" && cat @* current 2>/dev/null | grep -a -E -- "$2" | tail -n "$3"',
				"sh", d, e.filter, String(lines)];
			viewCommand = "cat " + d + "/{@*,current} | grep -aE '" + e.filter + "' | tail -n " + lines;
		} else if (e.filter !== "") {
			cmd = ["sh", "-c", 'grep -a -E -- "$2" "$1" | tail -n "$3"', "sh", e.path, e.filter, String(lines)];
			viewCommand = "grep -aE '" + e.filter + "' " + tilde(e.path) + " | tail -n " + lines;
		} else {
			cmd = ["tail", "-n", String(lines), "--", e.path];
			viewCommand = "tail -n " + lines + " " + tilde(e.path);
		}
		loading = true;
		tailer.exec(cmd);
	}

	// Newest lines are at the bottom: show them first.
	function scrollToEnd() {
		view.contentY = Math.max(0, view.contentHeight - view.height);
	}

	function follow() {
		const e = selected;
		const args = [scripts + "/login-logs-follow.sh"];
		if (e.kind === "qslog")
			args.push("--qslog");
		else if (e.filter !== "")
			args.push("--grep", e.filter);
		args.push(e.path);
		Quickshell.execDetached(args);
	}

	function openPath(p: string) {
		Quickshell.execDetached([Topics.root + "/quickshell/control/open-path.sh", p]);
	}

	// Typing in the filter takes keyboard focus from the window's key table;
	// Esc hands it back (to the window's top item, where KeyMap listens).
	function releaseFocus() {
		let p = ll;
		while (p.parent && p.parent.parent)
			p = p.parent;
		p.forceActiveFocus();
	}

	Connections {
		target: Topics
		function onReloadsChanged() { ll.refresh(); }
	}

	Process {
		id: lister
		running: true
		command: ["python3", "-I", ll.scripts + "/login-logs-list.py"]
		stdout: StdioCollector {
			onStreamFinished: {
				if (text.trim() === "")
					return;
				try {
					ll.info = JSON.parse(text);
					ll.error = "";
				} catch (e) {
					ll.error = "login-logs-list.py gave unreadable output";
					return;
				}
				// a log asked for by another section wins (once); then keep the
				// selection across a refresh; first time: the first log
				const want = ll.topicArg && ll.topicArg.path
					? (ll.flat.find(x => x.path === ll.topicArg.path && !x.filter) || ll.flat.find(x => x.path === ll.topicArg.path))
					: null;
				if (want) {
					const a = ll.topicArg;
					ll.topicArg = null;
					filterInput.text = "";
					ll.pick(a.grep ? Object.assign({}, want, {
						name: want.name + " · " + (a.label || a.grep),
						filter: a.grep,
						history: want.path.startsWith("/var/log/socklog/") || want.history,   // svlogd dir: search rotated files too
						synthetic: true
					}) : want);
					return;
				}
				ll.topicArg = null;
				const keep = !ll.selected ? null
					: ll.flat.find(x => x.path === ll.selected.path && x.filter === ll.selected.filter)
						|| (ll.selected.synthetic ? ll.selected : null);
				if (keep)
					ll.selected = keep;
				else if (ll.flat.length)
					ll.pick(ll.flat[0]);
			}
		}
		stderr: StdioCollector {
			id: listerErr
		}
		onExited: code => {
			if (code !== 0)
				ll.error = "login-logs-list.py failed (exit " + code + "): " + listerErr.text.trim().split("\n").pop()
					+ "  -  run it by hand: python3 -I " + ll.tilde(ll.scripts) + "/login-logs-list.py";
		}
	}

	Process {
		id: tailer
		stdout: StdioCollector {
			// quickshell log colours its output even with --no-color on some lines
			onStreamFinished: {
				ll.content = text.replace(/\x1b\[[0-9;]*m/g, "");
				Qt.callLater(ll.scrollToEnd);
			}
		}
		onExited: code => {
			ll.loading = false;
			if (code !== 0 && ll.content === "")
				ll.content = "(nothing read: exit " + code + ")";
		}
	}

	Timer {
		interval: 5000
		repeat: true
		running: auto.checked && !!ll.selected
		onTriggered: ll.load()
	}

	component Command: Text {
		color: Theme.overlay0
		font.family: "monospace"
		font.pixelSize: 11
		wrapMode: Text.WrapAnywhere
	}

	component Small: MochaButton {
		implicitWidth: Math.max(72, contentItem.implicitWidth + 22)
		implicitHeight: 28
	}

	component Fact: Row {
		property string key
		property string value
		property color valueColor: Theme.text
		property bool mono: false
		property string link: ""      // a path to open on click
		width: parent.width
		spacing: 12
		Text {
			width: 130
			text: key
			color: Theme.overlay0
			font.family: Theme.fontSans
			font.pixelSize: 13
		}
		Text {
			width: parent.width - 142
			text: value
			color: factLink.containsMouse ? Theme.mauve : valueColor
			font.underline: factLink.containsMouse
			wrapMode: Text.WrapAtWordBoundaryOrAnywhere
			font.family: mono ? "monospace" : Theme.fontSans
			font.pixelSize: mono ? 12 : 13
			MouseArea {
				id: factLink
				anchors.fill: parent
				enabled: link !== ""
				hoverEnabled: link !== ""
				cursorShape: link !== "" ? Qt.PointingHandCursor : Qt.ArrowCursor
				onClicked: ll.openPath(link)
			}
		}
	}

	// ---- login facts ----
	Column {
		id: top
		width: parent.width
		spacing: 10

		readonly property var lg: ll.info ? ll.info.login : null
		readonly property var gd: lg ? lg.greetd : null

		Row {
			spacing: 12
			Caption {
				anchors.verticalCenter: parent.verticalCenter
				text: "Login"
			}
			Small {
				text: lister.running ? "reading…" : "Refresh"
				enabled: !lister.running
				onClicked: ll.refresh()
			}
			Small {
				text: ll.factsOpen ? "Fold" : "Details"
				onClicked: ll.factsOpen = !ll.factsOpen
			}
		}

		Text {
			visible: !!top.gd && !ll.factsOpen
			width: parent.width
			elide: Text.ElideRight
			text: !top.gd ? "" : "greetd + tuigreet on VT " + top.gd.vt
				+ (top.lg.sessions.length ? "   ·   this login " + top.lg.sessions[0].start.replace(/:\d\d \+\d{4}$/, "") : "")
				+ (top.lg.boot ? "   ·   booted " + new Date(top.lg.boot * 1000).toLocaleString(Qt.locale(), "yyyy-MM-dd HH:mm") : "")
			color: Theme.subtext0
			font.family: Theme.fontSans
			font.pixelSize: 13
		}

		Text {
			visible: ll.error !== ""
			width: parent.width
			wrapMode: Text.WrapAtWordBoundaryOrAnywhere
			text: ll.error
			color: Theme.yellow
			font.family: Theme.fontSans
			font.pixelSize: 13
		}

		Rectangle {
			visible: !!top.lg && ll.factsOpen
			width: parent.width
			height: facts.implicitHeight + 24
			radius: 8
			color: Theme.mantle

			Column {
				id: facts
				x: 14
				y: 12
				width: parent.width - 28
				spacing: 6

				Fact {
					key: "Greeter"
					value: !top.gd ? "" : top.gd.readable
						? "greetd + tuigreet on VT " + top.gd.vt + ", as " + top.gd.user
						: "can't read " + top.gd.path
				}
				Fact {
					key: "Config"
					value: !top.gd ? "" : top.gd.path + (top.gd.stagedSame === true ? "  ·  same as the staged copy"
						: top.gd.stagedSame === false ? "  ·  DIFFERS from the staged copy" : "")
					valueColor: top.gd && top.gd.stagedSame === false ? Theme.yellow : Theme.text
					link: top.gd ? top.gd.staged : ""
				}
				Fact {
					key: "Session"
					value: top.gd ? top.gd.command : ""
					mono: true
				}
				Fact {
					visible: !!top.gd && top.gd.wrapper !== ""
					key: "Wrapper"
					value: top.gd ? ll.tilde(top.gd.wrapper) : ""
					link: top.gd ? top.gd.wrapper : ""
				}
				Fact {
					key: "Logins"
					value: !top.lg ? "" : top.lg.sessions.length === 0 ? "no river.log headers found"
						: top.lg.sessions.map((s, i) => s.start.replace(/:\d\d \+\d{4}$/, "") + (i === 0 ? " (this one)" : "")).join("   ·   ")
				}
				Fact {
					key: "Boot"
					value: top.lg && top.lg.boot ? new Date(top.lg.boot * 1000).toLocaleString(Qt.locale(), "yyyy-MM-dd HH:mm") : "—"
				}
				Fact {
					key: "Kernel console"
					value: !top.lg ? "" : top.lg.consoleTty12 ? "tty12 (console=tty12): boot and kernel messages on Ctrl+Alt+F12"
						: "console=tty12 is NOT on the kernel command line"
					valueColor: top.lg && !top.lg.consoleTty12 ? Theme.yellow : Theme.text
				}
				Fact {
					key: "Power menu rule"
					value: "installed copy unreadable (rules.d is polkitd's); staged: " + (top.lg ? ll.tilde(top.lg.powerRuleStaged) : "")
					link: top.lg ? top.lg.powerRuleStaged : ""
				}
			}
		}
	}

	// ---- the logs: list on the left, the chosen one on the right ----
	Item {
		id: browser
		anchors.top: top.bottom
		anchors.topMargin: 24
		anchors.left: parent.left
		anchors.right: parent.right
		anchors.bottom: parent.bottom
		anchors.bottomMargin: 8

		Caption {
			id: logsCaption
			text: "Logs  ·  " + ll.flat.length + " found"
		}

		// One pill per group, in the list's column (wrapping); the list below
		// shows only the lit one. The viewer column starts at the caption.
		Flow {
			id: pills
			anchors.top: logsCaption.bottom
			anchors.topMargin: 10
			anchors.left: parent.left
			width: list.width - 8
			spacing: 6

			Repeater {
				model: ll.groups
				delegate: Rectangle {
					id: pill
					required property var modelData
					readonly property bool lit: ll.group === modelData.name
					width: pillText.implicitWidth + 24
					height: 28
					radius: height / 2
					color: lit ? Theme.mauve : (pillHover.containsMouse ? Theme.surface0 : Theme.crust)
					border.width: 1
					border.color: lit ? Theme.mauve : Theme.surface0

					Text {
						id: pillText
						anchors.centerIn: parent
						textFormat: Text.StyledText
						text: pill.modelData.name + "&nbsp;&nbsp;<font color='"
							+ (pill.lit ? Theme.surface0 : Theme.overlay0) + "'>" + pill.modelData.count + "</font>"
						color: pill.lit ? Theme.mantle : Theme.text
						font.family: Theme.fontSans
						font.pixelSize: 12
					}
					MouseArea {
						id: pillHover
						anchors.fill: parent
						hoverEnabled: true
						cursorShape: Qt.PointingHandCursor
						onClicked: {
							ll.group = pill.modelData.name;
							list.positionViewAtBeginning();
						}
					}
				}
			}
		}

		ListView {
			id: list
			anchors.top: pills.bottom
			anchors.topMargin: 10
			anchors.left: parent.left
			anchors.bottom: parent.bottom
			width: Math.max(260, Math.min(380, parent.width * 0.36))
			clip: true
			boundsBehavior: Flickable.StopAtBounds
			model: ll.shownLogs
			spacing: 2

			delegate: Rectangle {
				id: row
				required property var modelData
				// a jump's grep view (synthetic) lights the log it searches
				readonly property bool isSel: !!ll.selected && ll.selected.path === modelData.path
					&& (ll.selected.filter === modelData.filter || (!!ll.selected.synthetic && !modelData.filter))
				width: list.width - 8
				height: 44
				radius: 6
				color: isSel ? Theme.surface0 : (rowHover.containsMouse ? Theme.crust : "transparent")
				border.width: isSel ? 1 : 0
				border.color: Theme.mauve

				Column {
					x: 10
					y: 5
					width: parent.width - 20
					spacing: 2
					Item {
						width: parent.width
						height: nameText.implicitHeight
						Text {
							id: nameText
							width: parent.width - sizeText.implicitWidth - 8
							elide: Text.ElideRight
							text: row.modelData.name
							color: row.modelData.readable ? Theme.text : Theme.overlay0
							font.family: Theme.fontSans
							font.pixelSize: 13
						}
						Text {
							id: sizeText
							anchors.right: parent.right
							text: !row.modelData.exists ? "missing" : !row.modelData.readable ? "root only"
								: ll.size(row.modelData.size) + "  ·  " + ll.ago(row.modelData.mtime)
							color: row.modelData.readable ? Theme.overlay0 : Theme.peach
							font.family: Theme.fontSans
							font.pixelSize: 11
						}
					}
					Text {
						width: parent.width
						elide: Text.ElideRight
						text: row.modelData.note
						color: Theme.overlay0
						font.family: Theme.fontSans
						font.pixelSize: 11
						font.italic: true
					}
				}

				MouseArea {
					id: rowHover
					anchors.fill: parent
					hoverEnabled: true
					cursorShape: Qt.PointingHandCursor
					onClicked: ll.pick(row.modelData)
				}
			}
		}

		// ---- viewer ----
		Column {
			id: viewer
			anchors.top: logsCaption.bottom
			anchors.topMargin: 8
			anchors.left: list.right
			anchors.leftMargin: 16
			anchors.right: parent.right
			anchors.bottom: parent.bottom
			spacing: 8

			readonly property var e: ll.selected

			Text {
				visible: !viewer.e
				text: "Pick a log on the left."
				color: Theme.overlay0
				font.family: Theme.fontSans
				font.pixelSize: 13
				font.italic: true
			}

			Text {
				id: pathText
				visible: !!viewer.e
				width: parent.width
				elide: Text.ElideMiddle
				text: viewer.e ? viewer.e.path : ""
				color: Theme.text
				font.family: "monospace"
				font.pixelSize: 13
			}

			Flow {
				id: buttons
				visible: !!viewer.e
				width: parent.width
				spacing: 6
				Small {
					text: "Follow"
					enabled: !!viewer.e && viewer.e.readable
					onClicked: ll.follow()
				}
				Small {
					text: "Open folder"
					enabled: !!viewer.e && viewer.e.exists
					onClicked: ll.openPath(viewer.e.kind === "dir" ? viewer.e.path : ll.dirOf(viewer.e.path))
				}
				Small {
					text: "Copy path"
					onClicked: Quickshell.execDetached(["wl-copy", viewer.e.path])
				}
				Small {
					text: ll.loading ? "reading…" : "Reload"
					enabled: !!viewer.e && viewer.e.readable && !ll.loading
					onClicked: ll.load()
				}
				MochaToggle {
					id: auto
					text: "every 5 s"
					enabled: !!viewer.e && viewer.e.readable
				}
			}

			// Unreadable (root's): say so, and how to read it.
			Column {
				visible: !!viewer.e && !viewer.e.readable
				width: parent.width
				spacing: 8
				Text {
					width: parent.width
					wrapMode: Text.WrapAtWordBoundaryOrAnywhere
					text: viewer.e ? (!viewer.e.exists ? "Doesn't exist right now." : "Only root can read this. "
						+ (viewer.e.note ? "(" + viewer.e.note + ")" : "")) : ""
					color: Theme.peach
					font.family: Theme.fontSans
					font.pixelSize: 13
				}
				Command {
					visible: !!viewer.e && viewer.e.rootCmd !== ""
					width: parent.width
					text: viewer.e ? "$ " + viewer.e.rootCmd : ""
					color: Theme.text
					font.pixelSize: 12
				}
			}

			// filter
			Rectangle {
				id: filterBox
				visible: !!viewer.e && viewer.e.readable
				width: parent.width
				height: 32
				radius: 6
				clip: true
				color: Theme.crust
				border.width: 1
				border.color: filterInput.activeFocus ? Theme.mauve : Theme.surface0

				TextInput {
					id: filterInput
					anchors.fill: parent
					anchors.leftMargin: 10
					anchors.rightMargin: 10
					verticalAlignment: TextInput.AlignVCenter
					color: Theme.text
					selectionColor: Theme.surface1
					font.family: "monospace"
					font.pixelSize: 12
					clip: true
					Keys.onEscapePressed: event => {
						if (text !== "")
							text = "";
						else
							ll.releaseFocus();
						event.accepted = true;
					}
				}
				Text {
					visible: filterInput.text === ""
					anchors.left: parent.left
					anchors.leftMargin: 10
					anchors.verticalCenter: parent.verticalCenter
					text: "filter these lines (Esc clears, Esc again leaves)"
					color: Theme.overlay0
					font.family: Theme.fontSans
					font.pixelSize: 12
					font.italic: true
				}
			}

			Rectangle {
				visible: !!viewer.e && viewer.e.readable
				width: parent.width
				height: Math.max(80, viewer.height - pathText.height - buttons.height - filterBox.height - footer.height - 4 * viewer.spacing)
				radius: 6
				color: Theme.crust

				Flickable {
					id: view
					anchors.fill: parent
					anchors.margins: 10
					clip: true
					boundsBehavior: Flickable.StopAtBounds
					contentWidth: Math.max(width, logText.implicitWidth)
					contentHeight: logText.implicitHeight

					TextEdit {
						id: logText
						readOnly: true
						selectByMouse: true
						text: ll.shownLines.join("\n")
						color: Theme.subtext0
						selectionColor: Theme.surface1
						selectedTextColor: Theme.text
						font.family: "monospace"
						font.pixelSize: 11
						textFormat: TextEdit.PlainText
					}
				}

				Text {
					visible: !ll.loading && ll.shownLines.length === 0
					anchors.centerIn: parent
					text: ll.content === "" ? "(empty)" : "no line matches"
					color: Theme.overlay0
					font.family: Theme.fontSans
					font.pixelSize: 13
					font.italic: true
				}
			}

			Command {
				id: footer
				visible: !!viewer.e && viewer.e.readable
				width: parent.width
				text: ll.viewCommand + "   ·   " + (filterInput.text === ""
					? ll.shownLines.length + " lines"
					: ll.shownLines.length + " matching")
					+ (viewer.e && viewer.e.size >= 0 ? "   ·   " + ll.size(viewer.e.size) + ", changed " + ll.ago(viewer.e.mtime) : "")
			}
		}
	}
}
