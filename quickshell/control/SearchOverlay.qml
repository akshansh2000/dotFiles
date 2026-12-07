// `/` search (2026-12-07, DESIGN §7 top pick 1): one box over every topic's
// title, its listed files, its doc text, and the keybindings. Titles and file
// paths also match fuzzily - the letters in order and close together ("pwbat"
// finds "Power & battery"); everything else needs each word as typed (fuzzy
// matching across long lines finds noise). Enter opens the hit's topic with the match highlighted
// in the docs panel; Shift+Enter on a file opens the file itself.
// Keybindings come from scripts/keybindings-list.py when it exists, read when
// the box opens; without it the other kinds still work.
import qs
import qs.services
import "widgets"
import Quickshell
import Quickshell.Io
import QtQuick

Rectangle {
	id: search

	signal picked(var hit, bool openFile)
	signal closed

	property alias text: input.text     // the typed query (also for tests)
	property var keyBlocks: []
	property int sel: 0
	readonly property string query: input.text.trim()
	readonly property string keysScript: Topics.root + "/quickshell/control/scripts/keybindings-list.py"

	color: Qt.rgba(Theme.crust.r, Theme.crust.g, Theme.crust.b, 0.85)

	function open() {
		input.text = "";
		sel = 0;
		keyReader.running = true;
		input.forceActiveFocus();
	}

	// ---- the index: rebuilt when topics or keybindings change ----
	function clean(line: string): string {
		return line.replace(/^\s*(#+|[-*]|>|\d+\.)\s*/, "").replace(/^\[!\w+\]\s*/, "")
			.replace(/`([^`]*)`/g, "$1").replace(/\*\*([^*]+)\*\*/g, "$1")
			.replace(/\[([^\]]+)\]\([^)]*\)/g, "$1").trim();
	}

	readonly property var index: {
		const out = [];
		for (const t of Topics.topics) {
			out.push({ kind: "topic", topic: t.id, title: t.title, label: t.title, detail: "", match: t.title, fuzzy: t.title });
			for (const g of t.groups)
				for (const e of g.entries)
					out.push({ kind: "file", topic: t.id, title: t.title, label: e.path, entry: e,
						detail: g.name + (e.note ? "  ·  " + e.note : ""), match: e.path + " " + e.note, fuzzy: e.path });
			let fence = false;
			for (const raw of (t.body || "").split("\n")) {
				if (raw.trim().startsWith("```")) {
					fence = !fence;
					continue;
				}
				const line = fence ? raw.trim() : clean(raw);
				if (line.length > 2)
					out.push({ kind: fence ? "command" : "doc", topic: t.id, title: t.title, label: line, detail: "", match: line });
			}
		}
		const hasKeysTopic = Topics.topics.some(t => t.id === "keybindings");
		for (const b of keyBlocks)
			for (const k of b.binds || []) {
				const combo = k.combo || ((k.mods || "") + " " + (k.key || "")).trim();
				out.push({ kind: "key", topic: hasKeysTopic ? "keybindings" : "", title: b.title, line: k.line || 0,
					label: combo + "   " + (k.action || ""),
					detail: b.title + (k.mode && k.mode !== "normal" ? "  ·  mode " + k.mode : "") + (k.comment ? "  ·  " + k.comment : ""),
					match: combo + " " + (k.action || "") + " " + (k.comment || "") + " " + b.title });
			}
		return out;
	}

	// Score one word against an entry; -1 = no match. Substring hits (in the
	// whole text) beat fuzzy ones (title / path only, letters within a span of
	// twice the word + 2), word starts beat the middle of a word, shorter
	// texts win.
	function score(word: string, text: string, fuzzyText: string): real {
		const s = text.toLowerCase();
		const i = s.indexOf(word);
		if (i >= 0) {
			const start = i === 0 || /[\s\/._\-&(]/.test(s[i - 1]);
			return 100 + (start ? 30 : 0) - i * 0.2 - s.length * 0.02;
		}
		if (!fuzzyText || word.length < 3)
			return -1;
		const f = fuzzyText.toLowerCase();
		let best = -1;
		// try every start of the first letter; keep the tightest span
		for (let from = f.indexOf(word[0]); from >= 0; from = f.indexOf(word[0], from + 1)) {
			let pos = from, ok = true;
			for (let k = 1; k < word.length && ok; k++) {
				pos = f.indexOf(word[k], pos + 1);
				ok = pos >= 0;
			}
			const span = pos - from + 1;
			if (ok && span <= word.length * 2 + 2) {
				const sc = 60 - (span - word.length) * 4 - f.length * 0.02;
				best = Math.max(best, sc);
			}
		}
		return best;
	}

	readonly property var weight: ({ topic: 60, file: 40, key: 25, command: 10, doc: 0 })

	readonly property var results: {
		const words = query.toLowerCase().split(/\s+/).filter(w => w !== "");
		if (!words.length)
			return [];
		const hits = [];
		for (const e of index) {
			let total = 0;
			for (const w of words) {
				const sc = score(w, e.match, e.fuzzy || "");
				if (sc < 0) {
					total = -1;
					break;
				}
				total += sc;
			}
			if (total >= 0)
				hits.push(Object.assign({ score: total + weight[e.kind] }, e));
		}
		hits.sort((a, b) => b.score - a.score);
		return hits.slice(0, 60);
	}
	onResultsChanged: sel = 0

	// The typed words, marked in a label (plain substring hits only).
	function mark(label: string): string {
		const esc = t => t.replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;");
		const words = query.toLowerCase().split(/\s+/).filter(w => w !== "");
		let out = "", i = 0;
		const low = label.toLowerCase();
		while (i < label.length) {
			let len = 0;
			for (const w of words)
				if (low.startsWith(w, i) && w.length > len)
					len = w.length;
			if (len) {
				out += "<span style='color:" + Theme.mauve + "'><b>" + esc(label.substr(i, len)) + "</b></span>";
				i += len;
			} else {
				out += esc(label[i]);
				i++;
			}
		}
		return out;
	}

	function move(d: int) {
		if (results.length)
			sel = (sel + d + results.length) % results.length;
		list.positionViewAtIndex(sel, ListView.Contain);
	}

	function choose(openFile: bool) {
		const h = results[sel];
		if (!h || h.topic === "")
			return;
		picked(h, openFile && h.kind === "file");
	}

	Process {
		id: keyReader
		// --no-check: skip gen-keybindings.sh --check (the init-is-stale test), not needed here
		command: ["sh", "-c", 'test -f "$1" && exec python3 -I "$1" --no-check', "sh", search.keysScript]
		stdout: StdioCollector {
			onStreamFinished: {
				try {
					search.keyBlocks = text.trim() ? (JSON.parse(text).blocks || []) : [];
				} catch (e) {
					search.keyBlocks = [];
				}
			}
		}
	}

	MouseArea {
		anchors.fill: parent      // a click outside the card closes the search
		onClicked: search.closed()
	}

	Rectangle {
		id: card
		anchors.horizontalCenter: parent.horizontalCenter
		y: Math.max(40, parent.height * 0.12)
		width: Math.min(820, parent.width - 80)
		height: Math.min(parent.height - y - 40, box.height + (search.query ? list.contentHeight + 24 : 0) + 56)
		radius: 10
		color: Theme.mantle
		border.width: 2
		border.color: Theme.mauve

		MouseArea { anchors.fill: parent }   // clicks inside stay inside

		Rectangle {
			id: box
			x: 24
			y: 24
			width: parent.width - 48
			height: 42
			radius: 6
			color: Theme.base
			border.width: 1
			border.color: Theme.surface1

			Text {
				id: glyph
				x: 12
				anchors.verticalCenter: parent.verticalCenter
				text: String.fromCodePoint(0xF0349)   // mdi magnify
				color: Theme.overlay0
				font.family: Theme.fontIcons
				font.pixelSize: 16
			}
			TextInput {
				id: input
				anchors.left: glyph.right
				anchors.leftMargin: 10
				anchors.right: parent.right
				anchors.rightMargin: 12
				anchors.verticalCenter: parent.verticalCenter
				color: Theme.text
				selectionColor: Theme.surface1
				font.family: Theme.fontSans
				font.pixelSize: 16
				clip: true

				Text {
					visible: !input.text
					text: "Search topics, files, docs, keys…"
					color: Theme.overlay0
					font: input.font
				}

				// Everything the list needs is taken here, so the window's own keys
				// (j/k, digits, Tab, Esc) never see it while the box is open.
				Keys.onPressed: event => {
					const ctrl = event.modifiers & Qt.ControlModifier;
					if (event.key === Qt.Key_Escape) {
						search.closed();
					} else if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) {
						search.choose(event.modifiers & Qt.ShiftModifier);
					} else if (event.key === Qt.Key_Down || event.key === Qt.Key_Tab || (ctrl && (event.key === Qt.Key_J || event.key === Qt.Key_N))) {
						search.move(1);
					} else if (event.key === Qt.Key_Up || event.key === Qt.Key_Backtab || (ctrl && (event.key === Qt.Key_K || event.key === Qt.Key_P))) {
						search.move(-1);
					} else {
						return;
					}
					event.accepted = true;
				}
			}
		}

		ListView {
			id: list
			anchors.top: box.bottom
			anchors.topMargin: 12
			anchors.left: box.left
			anchors.right: box.right
			anchors.bottom: parent.bottom
			anchors.bottomMargin: 20
			clip: true
			boundsBehavior: Flickable.StopAtBounds
			model: search.results
			spacing: 2

			delegate: Rectangle {
				id: row
				required property var modelData
				required property int index
				readonly property bool current: index === search.sel
				readonly property var kindStyle: ({
					topic: { label: "topic", color: Theme.mauve },
					file: { label: "file", color: Theme.blue },
					key: { label: "key", color: Theme.peach },
					command: { label: "cmd", color: Theme.green },
					doc: { label: "doc", color: Theme.subtext0 }
				})[modelData.kind]
				width: list.width
				height: col.implicitHeight + 12
				radius: 6
				color: current ? Theme.surface0 : (hover.containsMouse ? Theme.crust : "transparent")

				Text {
					id: badge
					x: 10
					y: 7
					width: 40
					text: row.kindStyle.label
					color: row.kindStyle.color
					font.family: "monospace"
					font.pixelSize: 11
				}
				Column {
					id: col
					anchors.left: badge.right
					anchors.leftMargin: 8
					anchors.right: parent.right
					anchors.rightMargin: 10
					y: 6
					spacing: 2
					Text {
						width: parent.width
						elide: Text.ElideRight
						textFormat: Text.StyledText
						text: search.mark(row.modelData.label)
						color: Theme.text
						font.family: row.modelData.kind === "file" || row.modelData.kind === "command" || row.modelData.kind === "key"
							? "monospace" : Theme.fontSans
						font.pixelSize: 13
					}
					Text {
						width: parent.width
						elide: Text.ElideRight
						visible: text !== ""
						text: row.modelData.kind === "topic" ? "" : (row.modelData.kind === "key" ? row.modelData.detail
							: row.modelData.title + (row.modelData.detail ? "  ·  " + row.modelData.detail : ""))
						color: Theme.overlay0
						font.family: Theme.fontSans
						font.pixelSize: 11
					}
				}
				MouseArea {
					id: hover
					anchors.fill: parent
					hoverEnabled: true
					cursorShape: Qt.PointingHandCursor
					onClicked: mouse => {
						search.sel = row.index;
						search.choose(mouse.modifiers & Qt.ShiftModifier);
					}
				}
			}
		}

		Text {
			visible: search.query !== "" && search.results.length === 0
			anchors.top: box.bottom
			anchors.topMargin: 16
			x: 28
			text: "Nothing matches."
			color: Theme.overlay0
			font.family: Theme.fontSans
			font.pixelSize: 13
			font.italic: true
		}
	}

	Text {
		anchors.horizontalCenter: card.horizontalCenter
		anchors.top: card.bottom
		anchors.topMargin: 8
		text: "Enter open  ·  Shift+Enter open the file  ·  ↑↓ / Tab / Ctrl+J K move  ·  Esc close"
		color: Theme.overlay0
		font.family: Theme.fontSans
		font.pixelSize: 11
	}
}
