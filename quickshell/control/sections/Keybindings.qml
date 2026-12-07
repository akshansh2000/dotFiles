// Keybindings (Control centre, 2026-12-07): every river binding from
// river/keybindings.conf, the source of truth, as cards per `## ` block, with
// a filter and "press a key, see what it does" (DESIGN.md §7, idea 6). The
// list is scripts/keybindings-list.py's JSON (also what `/` search reads).
// Nothing here changes river: edits happen in keybindings.conf (button), and
// the apply command is shown to copy, never run. Modifier ladder: Super =
// river, Alt = tmux. See docs/keybindings.md.
import qs
import qs.services
import "../widgets"
import Quickshell
import Quickshell.Io
import QtQuick

Item {
	id: kb

	readonly property string home: Quickshell.env("HOME")
	readonly property string scripts: Topics.root + "/quickshell/control/scripts/"
	readonly property string openPath: Topics.root + "/quickshell/control/open-path.sh"
	readonly property string applyCmd: "~/.config/river/gen-keybindings.sh --apply"

	property var info: null
	property string error: ""
	property int selectedLine: 0            // the row whose exact line shows
	property string copied: ""
	// Set by the window when another section (or `/` search) opens this one:
	// {filter: "text"} fills the filter, {line: N} selects that row.
	property var topicArg: null
	onTopicArgChanged: applyArg()

	// "Press a key": the last key the capture box got, and what it matched.
	property var pressed: null              // {combo, mods: [...], key, scan}
	readonly property var pressedHits: pressed ? lookup(pressed) : []

	readonly property var allBinds: {
		const out = [];
		for (const b of (info ? info.blocks : []))
			for (const x of b.binds)
				out.push(Object.assign({ block: b.title }, x));
		return out;
	}

	readonly property var shownBlocks: {
		const f = filterInput.text.trim().toLowerCase();
		const blocks = info ? info.blocks : [];
		if (f === "")
			return blocks;
		const out = [];
		for (const b of blocks) {
			const hit = b.title.toLowerCase().includes(f);
			const binds = hit ? b.binds : b.binds.filter(x => [x.combo, x.mods, x.key, x.action, x.comment]
				.some(s => s.toLowerCase().includes(f)));
			if (binds.length)
				out.push({ title: b.title, line: b.line, binds: binds });
		}
		return out;
	}
	readonly property int shownCount: shownBlocks.reduce((a, b) => a + b.binds.length, 0)

	function tilde(p: string): string {
		return p.startsWith(home) ? "~" + p.slice(home.length) : p;
	}

	function refresh() {
		if (!lister.running)
			lister.running = true;
	}

	function applyArg() {
		if (!topicArg)
			return;
		if (topicArg.filter !== undefined)
			filterInput.text = topicArg.filter;
		if (topicArg.line) {
			selectedLine = topicArg.line;
			Qt.callLater(scrollToSelected);
		}
		topicArg = null;
	}

	// Bring the selected row into view (a jump from `/` search).
	function scrollToSelected() {
		const find = it => {
			if (it.sel === true && it.modelData !== undefined)
				return it;
			for (let i = 0; i < it.children.length; i++) {
				const r = find(it.children[i]);
				if (r)
					return r;
			}
			return null;
		};
		const row = find(blocksCol);
		if (!row)
			return;
		const y = row.mapToItem(blocksCol, 0, 0).y;
		cards.contentY = Math.max(0, Math.min(cards.contentHeight - cards.height, y - cards.height / 3));
	}

	function copy(text: string) {
		Quickshell.execDetached(["wl-copy", "--", text]);
		copied = text;
		copiedTimer.restart();
	}

	// Put the keyboard on the capture box (also for `/` search, which could
	// open this section ready to listen).
	function focusCapture() {
		capture.forceActiveFocus();
	}

	// Typing in the filter or the capture box takes keyboard focus from the
	// window's key table; Esc hands it back to the window's top item, where
	// KeyMap listens (the way LoginLogs does it).
	function releaseFocus() {
		let p = kb;
		while (p.parent && p.parent.parent)
			p = p.parent;
		p.forceActiveFocus();
	}

	// ---- key names: a Qt key event -> river's (xkb keysym) names ----
	readonly property var keyNames: ({
		[Qt.Key_Return]: "Return", [Qt.Key_Enter]: "Return", [Qt.Key_Space]: "Space", [Qt.Key_Tab]: "Tab",
		[Qt.Key_Backtab]: "Tab", [Qt.Key_Backspace]: "BackSpace", [Qt.Key_Delete]: "Delete",
		[Qt.Key_Escape]: "Escape", [Qt.Key_Period]: "Period", [Qt.Key_Comma]: "Comma",
		[Qt.Key_Left]: "Left", [Qt.Key_Right]: "Right", [Qt.Key_Up]: "Up", [Qt.Key_Down]: "Down",
		[Qt.Key_Home]: "Home", [Qt.Key_End]: "End", [Qt.Key_PageUp]: "Prior", [Qt.Key_PageDown]: "Next",
		[Qt.Key_Insert]: "Insert", [Qt.Key_Print]: "Print", [Qt.Key_Minus]: "Minus", [Qt.Key_Equal]: "Equal",
		[Qt.Key_Slash]: "Slash", [Qt.Key_Backslash]: "Backslash", [Qt.Key_Semicolon]: "Semicolon",
		[Qt.Key_Apostrophe]: "Apostrophe", [Qt.Key_QuoteLeft]: "Grave", [Qt.Key_BracketLeft]: "BracketLeft",
		[Qt.Key_BracketRight]: "BracketRight",
		[Qt.Key_VolumeUp]: "XF86AudioRaiseVolume", [Qt.Key_VolumeDown]: "XF86AudioLowerVolume",
		[Qt.Key_VolumeMute]: "XF86AudioMute", [Qt.Key_MicMute]: "XF86AudioMicMute",
		[Qt.Key_MediaPlay]: "XF86AudioPlay", [Qt.Key_MediaTogglePlayPause]: "XF86AudioPlay",
		[Qt.Key_MediaNext]: "XF86AudioNext", [Qt.Key_MediaPrevious]: "XF86AudioPrev",
		[Qt.Key_LaunchMedia]: "XF86AudioMedia",
		[Qt.Key_MonBrightnessUp]: "XF86MonBrightnessUp", [Qt.Key_MonBrightnessDown]: "XF86MonBrightnessDown",
		[Qt.Key_KeyboardBrightnessUp]: "XF86KbdBrightnessUp", [Qt.Key_KeyboardBrightnessDown]: "XF86KbdBrightnessDown"
	})
	readonly property var modifierKeys: [Qt.Key_Shift, Qt.Key_Control, Qt.Key_Alt, Qt.Key_Meta, Qt.Key_Super_L,
		Qt.Key_Super_R, Qt.Key_AltGr, Qt.Key_Hyper_L, Qt.Key_Hyper_R]

	function describe(event): var {
		const mods = [];
		if (event.modifiers & Qt.MetaModifier) mods.push("Super");
		if (event.modifiers & Qt.ControlModifier) mods.push("Control");
		if (event.modifiers & Qt.AltModifier) mods.push("Alt");
		if (event.modifiers & Qt.ShiftModifier) mods.push("Shift");
		let key = "";
		// The top-row digits by position (xkb keycode = evdev + 8): Shift+1 is
		// "!" to Qt, but river matches Super+Shift 1 (2026-12-07).
		if (event.nativeScanCode >= 10 && event.nativeScanCode <= 19)
			key = String((event.nativeScanCode - 9) % 10);
		else if (event.key >= Qt.Key_A && event.key <= Qt.Key_Z)
			key = String.fromCharCode(event.key);
		else if (event.key >= Qt.Key_F1 && event.key <= Qt.Key_F35)
			key = "F" + (event.key - Qt.Key_F1 + 1);
		else if (keyNames[event.key] !== undefined)
			key = keyNames[event.key];
		else if (event.text !== "" && event.text.charCodeAt(0) > 32)
			key = event.text;
		else
			key = "0x" + event.key.toString(16);
		return { mods: mods, key: key, scan: event.nativeScanCode,
			combo: mods.concat(modifierKeys.includes(event.key) ? ["…"] : [key]).join("+") };
	}

	// Bindings for a pressed combo: same modifier set, same key (river's
	// keysym names are case-insensitive; "1-9" is a raw loop's range).
	function lookup(p: var): var {
		if (p.combo.endsWith("…"))
			return [];
		const want = p.mods.slice().sort().join("+");
		const k = p.key.toLowerCase();
		return allBinds.filter(b => {
			if (b.type !== "map")
				return false;
			const have = b.mods === "None" ? "" : b.mods.split("+").sort().join("+");
			if (have !== want)
				return false;
			const r = /^(\d)-(\d)$/.exec(b.key);
			return r ? (k.length === 1 && k >= r[1] && k <= r[2]) : b.key.toLowerCase() === k;
		});
	}

	Process {
		id: lister
		running: true
		command: ["python3", "-I", kb.scripts + "keybindings-list.py"]
		stdout: StdioCollector {
			onStreamFinished: {
				if (text.trim() === "")
					return;
				try {
					kb.info = JSON.parse(text);
					kb.error = "";
				} catch (e) {
					kb.error = "keybindings-list.py gave unreadable output";
				}
				kb.applyArg();
			}
		}
		stderr: StdioCollector { id: listerErr }
		onExited: code => {
			if (code !== 0 && !kb.info)
				kb.error = "keybindings-list.py failed (exit " + code + "): " + listerErr.text.trim().split("\n").pop();
		}
	}

	Connections {
		target: Topics
		function onReloadsChanged() { kb.refresh(); }
	}

	Timer {
		id: copiedTimer
		interval: 1500
		onTriggered: kb.copied = ""
	}

	component Small: MochaButton {
		implicitWidth: Math.max(72, contentItem.implicitWidth + 22)
		implicitHeight: 28
	}

	component Badge: Rectangle {
		property string label
		property color tint: Theme.peach
		width: badgeText.implicitWidth + 12
		height: 18
		radius: 9
		color: "transparent"
		border.width: 1
		border.color: tint
		Text {
			id: badgeText
			anchors.centerIn: parent
			text: parent.label
			color: parent.tint
			font.family: Theme.fontSans
			font.pixelSize: 10
		}
	}

	// ---- header: actions, capture, filter (fixed); the cards scroll below ----
	Column {
		id: header
		width: parent.width - 14
		spacing: 12

		Row {
			spacing: 8
			Small {
				text: "Edit keybindings.conf"
				onClicked: Quickshell.execDetached([kb.openPath, kb.info ? kb.info.file : kb.home + "/.config/river/keybindings.conf"])
			}
			Small {
				text: lister.running ? "reading…" : "Refresh"
				enabled: !lister.running
				onClicked: kb.refresh()
			}
			Text {
				anchors.verticalCenter: parent.verticalCenter
				leftPadding: 6
				text: kb.error !== "" ? kb.error : !kb.info ? ""
					: kb.allBinds.length + " bindings in " + kb.info.blocks.length + " blocks"
					+ (kb.info.errors.length ? "   ·   " + kb.info.errors.length + " bad line(s)" : "")
				color: kb.error !== "" || (kb.info && kb.info.errors.length) ? Theme.red : Theme.overlay0
				font.family: Theme.fontSans
				font.pixelSize: 13
			}
		}

		// The apply command: copy, don't run. Plus whether init's generated
		// block matches keybindings.conf (gen-keybindings.sh --check).
		Rectangle {
			width: parent.width
			height: 32
			radius: 6
			color: Theme.crust
			border.width: 1
			border.color: kb.info && kb.info.live.initStale === true ? Theme.yellow : Theme.surface0
			Text {
				anchors.left: parent.left
				anchors.leftMargin: 10
				anchors.right: copyApply.left
				anchors.verticalCenter: parent.verticalCenter
				elide: Text.ElideRight
				textFormat: Text.StyledText
				text: "<font color='" + Theme.overlay0 + "'>$</font> " + kb.applyCmd + "   <font color='"
					+ (kb.info && kb.info.live.initStale === true ? Theme.yellow : Theme.overlay0) + "'>"
					+ (!kb.info ? "" : kb.info.live.initStale === true ? "init is behind keybindings.conf: river runs the old block until you apply"
						: kb.info.live.initStale === false ? "init matches keybindings.conf" : "couldn't check init")
					+ "</font>"
				color: Theme.text
				font.family: "monospace"
				font.pixelSize: 12
			}
			Small {
				id: copyApply
				anchors.right: parent.right
				anchors.rightMargin: 2
				anchors.verticalCenter: parent.verticalCenter
				text: kb.copied === kb.applyCmd ? "copied" : "Copy"
				onClicked: kb.copy(kb.applyCmd)
			}
		}

		// "Press a key, see what it does."
		Rectangle {
			id: capture
			width: parent.width
			height: capCol.implicitHeight + 20
			radius: 8
			color: activeFocus ? Theme.crust : Theme.mantle
			border.width: 1
			border.color: activeFocus ? Theme.mauve : Theme.surface0
			activeFocusOnTab: false

			// Take every key while focused, so the window's key table (j/k, q,
			// digits...) doesn't act on them; Esc leaves.
			Keys.onPressed: event => {
				event.accepted = true;
				if (event.key === Qt.Key_Escape && event.modifiers === Qt.NoModifier) {
					kb.releaseFocus();
					return;
				}
				kb.pressed = kb.describe(event);
			}
			Keys.onReleased: event => event.accepted = true

			MouseArea {
				anchors.fill: parent
				cursorShape: Qt.PointingHandCursor
				onClicked: capture.forceActiveFocus()
			}

			Column {
				id: capCol
				x: 12
				y: 10
				width: parent.width - 24
				spacing: 6

				Text {
					width: parent.width
					wrapMode: Text.WrapAtWordBoundaryOrAnywhere
					text: !capture.activeFocus ? "Press a key, see what it does: click here, then press keys (Esc leaves)."
						: !kb.pressed ? "Listening… press a key or a combo."
						: kb.pressed.combo
					color: capture.activeFocus && kb.pressed ? Theme.text : Theme.overlay0
					font.family: capture.activeFocus && kb.pressed ? "monospace" : Theme.fontSans
					font.pixelSize: capture.activeFocus && kb.pressed ? 16 : 13
					font.bold: capture.activeFocus && !!kb.pressed
				}

				Repeater {
					model: capture.activeFocus ? kb.pressedHits : []
					delegate: Text {
						required property var modelData
						width: capCol.width
						wrapMode: Text.WrapAtWordBoundaryOrAnywhere
						textFormat: Text.StyledText
						text: "<b>" + modelData.action.replace(/&/g, "&amp;").replace(/</g, "&lt;") + "</b>"
							+ (modelData.mode !== "normal" ? "  <font color='" + Theme.peach + "'>[" + modelData.mode + "]</font>" : "")
							+ "   <font color='" + Theme.overlay0 + "'>" + modelData.block.replace(/&/g, "&amp;").replace(/</g, "&lt;")
							+ " · line " + modelData.line + "</font>"
						color: Theme.green
						font.family: Theme.fontSans
						font.pixelSize: 13
					}
				}

				Text {
					visible: capture.activeFocus
					width: parent.width
					wrapMode: Text.WrapAtWordBoundaryOrAnywhere
					text: kb.pressed && !kb.pressed.combo.endsWith("…") && kb.pressedHits.length === 0
						? "Not bound in river: this window got the key, so apps get it too. (Bound combos never reach here.)"
						: "river acts on its own combos (most Super+…, the media keys) before any window sees them, so those arrive as nothing here: type one in the filter instead (e.g. super+shift+q)."
					color: Theme.overlay0
					font.family: Theme.fontSans
					font.pixelSize: 12
					font.italic: true
				}
			}
		}

		// filter
		Rectangle {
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
				onTextChanged: cards.contentY = 0
				Keys.onEscapePressed: event => {
					if (text !== "")
						text = "";
					else
						kb.releaseFocus();
					event.accepted = true;
				}
			}
			Text {
				visible: filterInput.text === ""
				anchors.left: parent.left
				anchors.leftMargin: 10
				anchors.verticalCenter: parent.verticalCenter
				text: "filter: key, modifiers, action or comment (Esc clears, Esc again leaves)"
				color: Theme.overlay0
				font.family: Theme.fontSans
				font.pixelSize: 12
				font.italic: true
			}
			Text {
				visible: filterInput.text !== ""
				anchors.right: parent.right
				anchors.rightMargin: 10
				anchors.verticalCenter: parent.verticalCenter
				text: kb.shownCount + " match" + (kb.shownCount === 1 ? "" : "es")
				color: Theme.overlay0
				font.family: Theme.fontSans
				font.pixelSize: 12
			}
		}

		Repeater {
			model: kb.info ? kb.info.errors : []
			delegate: Text {
				required property var modelData
				width: header.width
				elide: Text.ElideRight
				text: "line " + modelData.line + ": " + modelData.message + (modelData.text ? "   " + modelData.text : "")
				color: Theme.red
				font.family: "monospace"
				font.pixelSize: 11
			}
		}
	}

	// ---- the blocks ----
	Flickable {
		id: cards
		anchors.top: header.bottom
		anchors.topMargin: 14
		anchors.left: parent.left
		anchors.right: parent.right
		anchors.bottom: parent.bottom
		contentWidth: width
		contentHeight: blocksCol.implicitHeight + 24
		clip: true
		boundsBehavior: Flickable.StopAtBounds

		Column {
			id: blocksCol
			width: cards.width - 14
			spacing: 12

			Text {
				visible: !!kb.info && kb.shownBlocks.length === 0
				text: "Nothing matches."
				color: Theme.overlay0
				font.family: Theme.fontSans
				font.pixelSize: 13
				font.italic: true
			}

			Repeater {
				model: kb.shownBlocks
				delegate: Rectangle {
					id: card
					required property var modelData
					width: blocksCol.width
					height: cardCol.implicitHeight + 24
					radius: 8
					color: Theme.mantle

					Column {
						id: cardCol
						x: 14
						y: 12
						width: parent.width - 28
						spacing: 4

						Text {
							bottomPadding: 4
							textFormat: Text.StyledText
							text: (card.modelData.title || "(before the first heading)").replace(/&/g, "&amp;").replace(/</g, "&lt;")
								+ "&nbsp;&nbsp;&nbsp;<font size='2' color='" + Theme.overlay0 + "'>" + card.modelData.binds.length
								+ "  ·  line " + card.modelData.line + "</font>"
							color: Theme.text
							font.family: Theme.fontSans
							font.pixelSize: 15
							font.bold: true
						}

						Repeater {
							model: card.modelData.binds
							delegate: Column {
								id: row
								required property var modelData
								required property int index
								readonly property bool sel: kb.selectedLine === modelData.line
								// the comment run shows once, above its first row
								readonly property bool newComment: modelData.comment !== ""
									&& (index === 0 || card.modelData.binds[index - 1].comment !== modelData.comment)
								width: cardCol.width
								spacing: 2

								Text {
									visible: row.newComment
									width: parent.width
									topPadding: row.index === 0 ? 0 : 6
									wrapMode: Text.WrapAtWordBoundaryOrAnywhere
									text: row.modelData.comment
									color: Theme.overlay0
									font.family: Theme.fontSans
									font.pixelSize: 12
									font.italic: true
								}

								Rectangle {
									width: parent.width
									height: Math.max(26, actionText.implicitHeight + 8)
									radius: 5
									color: row.sel ? Theme.surface0 : rowMa.containsMouse ? Theme.crust : "transparent"

									Row {
										x: 6
										anchors.verticalCenter: parent.verticalCenter
										spacing: 10
										Text {
											id: comboText
											width: 210
											anchors.verticalCenter: parent.verticalCenter
											elide: Text.ElideRight
											text: row.modelData.combo
											color: Theme.mauve
											font.family: "monospace"
											font.pixelSize: 12
											font.bold: true
										}
										Badge {
											visible: row.modelData.mode !== "normal"
											anchors.verticalCenter: parent.verticalCenter
											label: row.modelData.mode.replace(/,/g, " + ")
										}
										Badge {
											visible: row.modelData.type !== "map"
											anchors.verticalCenter: parent.verticalCenter
											label: row.modelData.type
											tint: Theme.blue
										}
										Text {
											id: actionText
											width: cardCol.width - 12 - comboText.width - 10
												- (row.modelData.mode !== "normal" ? 80 : 0) - (row.modelData.type !== "map" ? 60 : 0)
											anchors.verticalCenter: parent.verticalCenter
											wrapMode: Text.WrapAnywhere
											maximumLineCount: row.sel ? 6 : 1
											elide: Text.ElideRight
											text: row.modelData.action
											color: Theme.text
											font.family: "monospace"
											font.pixelSize: 12
										}
									}

									MouseArea {
										id: rowMa
										anchors.fill: parent
										hoverEnabled: true
										cursorShape: Qt.PointingHandCursor
										onClicked: kb.selectedLine = row.sel ? 0 : row.modelData.line
									}
								}

								// The exact keybindings.conf line, for the clicked row.
								Row {
									visible: row.sel
									width: parent.width
									spacing: 8
									leftPadding: 6
									Text {
										width: parent.width - copyLine.width - 20
										anchors.verticalCenter: parent.verticalCenter
										wrapMode: Text.WrapAnywhere
										text: row.modelData.line + ":  " + row.modelData.text.replace(/\t/g, "    ")
										color: Theme.subtext0
										font.family: "monospace"
										font.pixelSize: 11
									}
									Small {
										id: copyLine
										text: kb.copied === row.modelData.text ? "copied" : "Copy line"
										onClicked: kb.copy(row.modelData.text)
									}
								}
							}
						}
					}
				}
			}
		}
	}
}
