// Overview (Control centre, 2026-12-03): the landing page. The system at a
// glance, then every topic's `checks:` rolled up into one health list
// (DESIGN.md §7, idea 12 - the rice-check idea). Both come from
// scripts/overview-status.py, run async: on load, on every Topics reload
// (`r`, or a doc edit), when the window is shown again, and on Refresh.
// Nothing polls. A topic's title jumps to it: the openTopic signal, which
// ControlCentre.qml connects to (2026-12-07; before that a quickshell ipc
// call). See docs/overview.md.
import qs
import qs.services
import "../widgets"
import Quickshell
import Quickshell.Io
import QtQuick

// The list grows with every topic, so this section scrolls itself, within
// the size the Loader gives it.
Flickable {
	id: ov

	readonly property string script: Topics.root + "/quickshell/control/scripts/overview-status.py"

	property var tiles: []
	property var git: ({})
	property string glanceError: ""
	property string generated: ""

	property var results: []           // one per check, from the last finished run
	property string checkError: ""
	property bool checksPending: false
	property real lastRefresh: 0

	// Every check of every topic, flattened for the script: {topic, type, value}.
	readonly property var checkItems: {
		const out = [];
		for (const t of Topics.topics)
			for (const c of (t.checks || []))
				out.push({ topic: t.id, type: c.type, value: c.value });
		return out;
	}
	readonly property int failCount: results.filter(r => r.state === "fail").length
	readonly property int unknownCount: results.filter(r => r.state === "unknown").length

	// Topics with checks, grouped: failing (or unknown) ones first, each in
	// the docs' order; then the all-OK ones. Topics without checks: noChecks.
	readonly property var rows: {
		const bad = [], good = [];
		for (const t of Topics.topics) {
			const rs = results.filter(r => r.topic === t.id);
			if (!rs.length)
				continue;
			const row = {
				id: t.id, title: t.title, results: rs,
				fails: rs.filter(r => r.state === "fail").length,
				unknown: rs.filter(r => r.state === "unknown").length
			};
			(row.fails || row.unknown ? bad : good).push(row);
		}
		return bad.concat(good);
	}
	readonly property var noChecks: Topics.topics.filter(t => !(t.checks || []).length).map(t => t.title)

	contentWidth: width
	contentHeight: page.implicitHeight + 24
	clip: true
	boundsBehavior: Flickable.StopAtBounds

	function refresh() {
		lastRefresh = Date.now();
		glance.running = true;     // a no-op if it's still running
		runChecks();
	}

	function runChecks() {
		if (checker.running) {
			checksPending = true;
			return;
		}
		checker.command = ["python3", "-I", script, "checks", JSON.stringify(checkItems)];
		checker.running = true;
	}

	signal openTopic(string id, var arg)

	function checkLabel(r): string {
		return r.type + " " + r.value;
	}

	Component.onCompleted: refresh()

	// `r` and doc edits re-read the topics (checks may have changed).
	Connections {
		target: Topics
		function onReloadsChanged() { ov.refresh(); }
	}

	// The window is hidden, not destroyed, so this section stays loaded while
	// it's closed: re-check when it's shown again instead of polling.
	Connections {
		target: ov.Window.window
		function onVisibleChanged() {
			if (ov.Window.window.visible && Date.now() - ov.lastRefresh > 10000)
				ov.refresh();
		}
	}

	Process {
		id: glance
		command: ["python3", "-I", ov.script, "glance"]
		stdout: StdioCollector {
			onStreamFinished: {
				try {
					const d = JSON.parse(text);
					ov.tiles = d.tiles;
					ov.git = d.git;
					ov.generated = d.generated;
					ov.glanceError = "";
				} catch (e) {
					ov.glanceError = "overview-status.py glance gave no usable output (is python3 installed?)";
				}
			}
		}
	}

	Process {
		id: checker
		stdout: StdioCollector {
			onStreamFinished: {
				try {
					const d = JSON.parse(text);
					if (d.error) {
						ov.checkError = d.error;
					} else {
						ov.results = d.results;
						ov.checkError = "";
					}
				} catch (e) {
					ov.checkError = "overview-status.py checks gave no usable output (is python3 installed?)";
				}
			}
		}
		onExited: if (ov.checksPending) {
			ov.checksPending = false;
			ov.runChecks();
		}
	}

	component Command: Text {
		color: Theme.overlay0
		font.family: "monospace"
		font.pixelSize: 11
		width: parent.width
		wrapMode: Text.WrapAnywhere
	}

	component Glyph: Text {
		property int code
		text: String.fromCodePoint(code)
		font.family: Theme.fontIcons
		font.pixelSize: 15
	}

	// Tiles share the row evenly: as many as fit at >= 150 px each.
	readonly property int tileCols: Math.max(1, Math.floor((width + 10) / 160))
	readonly property real tileWidth: (width - (tileCols - 1) * 10) / tileCols

	component Stat: Rectangle {
		property var tile
		width: ov.tileWidth
		height: 74
		radius: 8
		color: Theme.mantle
		Column {
			anchors.fill: parent
			anchors.margins: 10
			spacing: 3
			Caption { text: tile.label }
			Text {
				width: parent.width
				elide: Text.ElideRight
				text: tile.value
				color: tile.tone === "bad" ? Theme.red : tile.tone === "warn" ? Theme.yellow : Theme.text
				font.family: Theme.fontSans
				font.pixelSize: 16
			}
			Text {
				width: parent.width
				elide: Text.ElideRight
				text: tile.sub
				color: Theme.overlay0
				font.family: Theme.fontSans
				font.pixelSize: 12
			}
		}
	}

	// A topic title that jumps to that topic.
	component TopicLink: Text {
		id: link
		property string topicId
		color: hover.containsMouse ? Theme.mauve : Theme.text
		font.family: Theme.fontSans
		font.pixelSize: 14
		font.bold: true
		font.underline: hover.containsMouse
		MouseArea {
			id: hover
			anchors.fill: parent
			hoverEnabled: true
			cursorShape: Qt.PointingHandCursor
			onClicked: ov.openTopic(link.topicId, null)
		}
	}

	Column {
		id: page
		width: ov.width
		spacing: 28

		// ---- system at a glance ----
		Column {
			width: parent.width
			spacing: 10

			Caption { text: "System" }

			Text {
				visible: ov.glanceError !== ""
				width: parent.width
				wrapMode: Text.Wrap
				text: ov.glanceError
				color: Theme.yellow
				font.family: Theme.fontSans
				font.pixelSize: 13
			}

			Flow {
				width: parent.width
				spacing: 10
				Repeater {
					model: ov.tiles
					delegate: Stat {
						required property var modelData
						tile: modelData
					}
				}
			}

			// The dotfiles repo: click opens it (yazi, via open-path.sh).
			Rectangle {
				visible: !!ov.git.branch || !!ov.git.error
				width: parent.width
				height: repo.implicitHeight + 20
				radius: 8
				color: repoHover.containsMouse ? Theme.surface0 : Theme.mantle

				Row {
					id: repo
					x: 12
					y: 10
					width: parent.width - 24
					spacing: 12
					Glyph {
						code: 0xF062C   // source-branch
						color: (ov.git.changed || 0) > 0 ? Theme.yellow : Theme.green
						anchors.verticalCenter: parent.verticalCenter
					}
					Column {
						width: parent.width - 30
						spacing: 3
						Text {
							width: parent.width
							wrapMode: Text.Wrap
							text: ov.git.error ? (ov.git.root || "~/.config") + "   " + ov.git.error
								: ov.git.root + "  on  " + ov.git.branch
									+ "   ·   " + (ov.git.changed ? ov.git.changed + " changed"
										+ (ov.git.untracked ? " (" + ov.git.untracked + " untracked)" : "") : "clean")
									+ (ov.git.ahead ? "   ·   " + ov.git.ahead + " to push" : "")
									+ (ov.git.behind ? "   ·   " + ov.git.behind + " behind" : "")
							color: ov.git.error ? Theme.yellow : Theme.text
							font.family: Theme.fontSans
							font.pixelSize: 13
						}
						Text {
							visible: !!ov.git.last_hash
							width: parent.width
							elide: Text.ElideRight
							text: "last commit " + ov.git.last_hash + "  " + ov.git.last_subject + "   (" + ov.git.last_age + ")"
							color: Theme.overlay0
							font.family: Theme.fontSans
							font.pixelSize: 12
						}
					}
				}
				MouseArea {
					id: repoHover
					anchors.fill: parent
					hoverEnabled: true
					cursorShape: Qt.PointingHandCursor
					onClicked: Quickshell.execDetached([Topics.root + "/quickshell/control/open-path.sh", Topics.root])
				}
			}

			Command {
				text: "/proc, /sys, river -version, git status --porcelain --branch, git log -1"
					+ (ov.generated ? "   (read " + ov.generated + ")" : "")
			}
		}

		// ---- health: every topic's checks ----
		Column {
			width: parent.width
			spacing: 12

			Caption { text: "Health" }

			Row {
				spacing: 14
				Glyph {
					anchors.verticalCenter: parent.verticalCenter
					font.pixelSize: 20
					code: ov.failCount ? 0xF0159 : ov.unknownCount ? 0xF02D7 : 0xF05E0   // close-/help-/check-circle
					color: ov.failCount ? Theme.red : ov.unknownCount ? Theme.yellow : Theme.green
					visible: ov.results.length > 0
				}
				Text {
					anchors.verticalCenter: parent.verticalCenter
					text: {
						if (Topics.reloads === 0)
							return "reading the topics…";
						if (!ov.checkItems.length)
							return "No topic has checks yet";
						if (!ov.results.length)
							return "checking…";
						const n = ov.results.length + (ov.results.length === 1 ? " check" : " checks");
						if (!ov.failCount && !ov.unknownCount)
							return n + ", all OK";
						return n + ":  " + [ov.failCount ? ov.failCount + " failing" : "",
							ov.unknownCount ? ov.unknownCount + " not understood" : ""].filter(s => s).join(",  ");
					}
					color: ov.failCount ? Theme.red : ov.unknownCount ? Theme.yellow : Theme.text
					font.family: Theme.fontSans
					font.pixelSize: 15
				}
				MochaButton {
					text: checker.running || glance.running ? "Checking…" : "Refresh"
					enabled: !checker.running
					onClicked: ov.refresh()
				}
			}

			Text {
				visible: ov.checkError !== ""
				width: parent.width
				wrapMode: Text.Wrap
				text: "Couldn't run the checks: " + ov.checkError
				color: Theme.yellow
				font.family: Theme.fontSans
				font.pixelSize: 13
			}

			Repeater {
				model: ov.rows

				delegate: Loader {
					required property var modelData
					width: parent.width
					sourceComponent: modelData.fails || modelData.unknown ? badRow : goodRow
					onLoaded: item.row = modelData
				}
			}

			Text {
				visible: ov.noChecks.length > 0
				width: parent.width
				wrapMode: Text.Wrap
				text: "No checks yet: " + ov.noChecks.join(", ")
				color: Theme.overlay0
				font.family: Theme.fontSans
				font.pixelSize: 12
				font.italic: true
			}

			Command {
				text: "from each doc's checks:   sv: NAME = sv status ~/.local/sv/NAME   ·   path: P = test -e P\n"
					+ "proc: NAME = a process named NAME runs   ·   enabled: NAME = test -e /var/service/NAME   ·   pkg: NAME = xbps-query NAME   ·   fresh: PATH AGE = PATH modified less than AGE (30m, 48h, 7d) ago"
			}
		}
	}

	// A topic with failing (or not understood) checks: expanded, one line per
	// problem with its detail and the command behind it.
	Component {
		id: badRow
		Rectangle {
			id: card
			property var row: ({ results: [] })
			readonly property var problems: row.results.filter(r => r.state !== "ok")
			readonly property var fine: row.results.filter(r => r.state === "ok")
			height: body.implicitHeight + 24
			radius: 8
			color: Theme.mantle
			border.width: 1
			border.color: row.fails ? Theme.red : Theme.yellow

			Column {
				id: body
				x: 14
				y: 12
				width: parent.width - 28
				spacing: 8

				Row {
					spacing: 10
					Glyph {
						code: card.row.fails ? 0xF0159 : 0xF02D7
						color: card.row.fails ? Theme.red : Theme.yellow
						anchors.verticalCenter: parent.verticalCenter
					}
					TopicLink {
						text: card.row.title || ""
						topicId: card.row.id || ""
						anchors.verticalCenter: parent.verticalCenter
					}
					Text {
						anchors.verticalCenter: parent.verticalCenter
						text: [card.row.fails ? card.row.fails + " failing" : "",
							card.row.unknown ? card.row.unknown + " not understood" : ""].filter(s => s).join(", ")
							+ " of " + card.row.results.length
						color: Theme.overlay0
						font.family: Theme.fontSans
						font.pixelSize: 12
					}
				}

				Repeater {
					model: card.problems
					delegate: Column {
						required property var modelData
						x: 25
						width: body.width - 25
						spacing: 2
						Text {
							width: parent.width
							wrapMode: Text.WrapAnywhere
							text: ov.checkLabel(modelData) + "   " + modelData.detail
							color: modelData.state === "fail" ? Theme.red : Theme.yellow
							font.family: "monospace"
							font.pixelSize: 13
						}
						Command {
							visible: modelData.command !== ""
							text: modelData.command
						}
					}
				}

				Text {
					visible: card.fine.length > 0
					x: 25
					width: body.width - 25
					wrapMode: Text.Wrap
					text: "OK: " + card.fine.map(r => ov.checkLabel(r)).join("  ·  ")
					color: Theme.overlay0
					font.family: "monospace"
					font.pixelSize: 11
				}
			}
		}
	}

	// A topic whose checks all pass: one compact line (its checks wrap under
	// themselves when the panel is narrow).
	Component {
		id: goodRow
		Item {
			id: good
			property var row: ({ results: [] })
			implicitHeight: Math.max(title.implicitHeight, names.implicitHeight)
			Glyph {
				id: mark
				code: 0xF05E0   // check-circle
				color: Theme.green
				y: (title.implicitHeight - implicitHeight) / 2
			}
			TopicLink {
				id: title
				x: mark.width + 10
				text: good.row.title || ""
				topicId: good.row.id || ""
				font.bold: false
				font.pixelSize: 13
			}
			Text {
				id: names
				x: title.x + title.implicitWidth + 12
				y: (title.implicitHeight - font.pixelSize * 1.4) / 2 + 1
				width: Math.max(80, good.width - x)
				wrapMode: Text.Wrap
				text: good.row.results.map(r => ov.checkLabel(r) + (r.type === "sv" ? " (" + r.detail + ")" : "")).join("  ·  ")
				color: Theme.overlay0
				font.family: "monospace"
				font.pixelSize: 11
			}
		}
	}
}
