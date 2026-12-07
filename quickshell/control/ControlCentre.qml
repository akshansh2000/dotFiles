// The Control centre window (2026-11-13): sections on the left, the chosen
// topic's controls in the centre, its docs and files on the right. Topics
// come from docs/*.md through the Topics service; a topic gets controls when
// sections/<Id>.qml exists (topics.py reports it as `controls`). See DESIGN.md.
import qs
import qs.services
import "."
import "widgets"
import Quickshell
import QtQuick

FloatingWindow {
	id: cc

	property int current: 0
	property bool shown: false
	property bool helpShown: false
	property bool searchShown: false
	property int focusPanel: 0          // 0 sections, 1 controls, 2 docs (Tab)
	readonly property var topic: Topics.topics.length ? Topics.topics[Math.min(current, Topics.topics.length - 1)] : null

	function step(delta: int) {
		if (focusPanel === 2)
			right.scrollBy(delta * 80);
		else
			jump(current + delta);
	}

	function jump(index: int) {
		if (index >= 0 && index < Topics.topics.length)
			current = index;
	}

	function reload() {
		Topics.reload();
	}

	// `/` search (SearchOverlay.qml, 2026-12-07).
	function openSearch() {
		searchShown = true;
		searchBox.open();
	}

	function closeSearch() {
		searchShown = false;
		content.forceActiveFocus();
	}

	// A search hit: its topic, with the match marked in the docs panel (a
	// file hit selects its chip instead); Shift+Enter on a file opens it.
	function openHit(hit: var, openFile: bool) {
		closeSearch();
		if (openFile) {
			Quickshell.execDetached([Topics.root + "/quickshell/control/open-path.sh", hit.entry.full]);
			return;
		}
		// a key hit: the Keybindings section selects that keybindings.conf line
		openTopicWith(hit.topic, hit.kind === "key" ? { line: hit.line } : null);
		if (hit.kind === "file") {
			right.selected = hit.entry;
			right.scrollBy(100000);          // the file chips are at the end
		} else if (hit.kind === "doc" || hit.kind === "command") {
			const q = searchBox.query;
			right.highlight = hit.label.toLowerCase().includes(q.toLowerCase()) ? q
				: q.split(/\s+/).reduce((a, b) => b.length > a.length ? b : a, "");
		}
	}

	// On a first open the topics may not be read yet: remember the request
	// and apply it when they arrive.
	property string pendingTopic: ""

	function openTopic(id: string) {
		const i = Topics.topics.findIndex(t => t.id === id);
		if (i >= 0) {
			current = i;
			currentId = id;
			pendingTopic = "";
		} else {
			pendingTopic = id;
		}
	}

	// A section can open another topic and hand it something (2026-12-07):
	// it declares `signal openTopic(string id, var arg)`; the arg reaches the
	// new section's `topicArg` property, if it has one, once it has loaded
	// (Services -> Login & logs with that service's log picked).
	property var topicArg: null

	function openTopicWith(id: string, arg: var) {
		topicArg = arg === undefined ? null : arg;
		openTopic(id);
	}

	// The open topic is remembered by id, not only by its place in the list:
	// a doc added or removed while the window is open shifts the indexes, and
	// the window used to jump to whatever topic took the old place (seen
	// 2026-12-03, Storage -> Power when services.md appeared).
	property string currentId: ""

	// Read the list itself, not `topic`: in this handler that binding may
	// still hold the previous topic (seen in testing, 2026-12-07).
	function syncId() {
		const n = Topics.topics.length;
		if (n)
			currentId = Topics.topics[Math.min(current, n - 1)].id;
	}

	onCurrentChanged: syncId()
	Component.onCompleted: syncId()

	Connections {
		target: Topics
		function onTopicsChanged() {
			if (cc.pendingTopic !== "") {
				cc.openTopic(cc.pendingTopic);
				return;
			}
			const i = cc.currentId === "" ? -1 : Topics.topics.findIndex(t => t.id === cc.currentId);
			if (i >= 0)
				cc.current = i;
			else
				cc.syncId();
		}
	}

	title: "Control centre"
	implicitWidth: 1200
	implicitHeight: 760
	visible: shown
	color: Theme.base

	Item {
		id: content
		anchors.fill: parent
		focus: true

		KeyMap {
			id: keymap
		}

		Keys.onPressed: event => event.accepted = keymap.handle(event, cc)

		SectionList {
			id: left
			width: 230
			anchors.top: parent.top
			anchors.bottom: parent.bottom
			anchors.left: parent.left
			topics: Topics.topics
			current: cc.current
			focused: cc.focusPanel === 0
			onPicked: index => cc.current = index
		}

		DocPanel {
			id: right
			// Fit the widest file chip in ANY topic (so switching topics doesn't
			// shift the panels), at least 500 px, at most 40% of the window.
			width: Math.max(500, Math.min(cc.width * 0.4, right.neededWidth(Topics.topics)))
			anchors.top: parent.top
			anchors.bottom: parent.bottom
			anchors.right: parent.right
			topic: cc.topic
			focused: cc.focusPanel === 2
		}

		Item {
			id: centre
			anchors.top: parent.top
			anchors.bottom: parent.bottom
			anchors.left: left.right
			anchors.right: right.left
			anchors.margins: 32
			anchors.topMargin: 36

			Text {
				id: heading
				text: cc.topic ? cc.topic.title : ""
				color: Theme.text
				font.family: Theme.fontSans
				font.pixelSize: 22
				font.bold: true
			}

			// A topic's own controls, when sections/<Id>.qml exists ... The
			// Loader fills the rest of the centre (bottom anchor, 2026-12-07), so
			// the section gets that size and a long one scrolls inside itself.
			Loader {
				id: controls
				anchors.top: heading.bottom
				anchors.topMargin: 26
				anchors.left: parent.left
				anchors.right: parent.right
				anchors.bottom: parent.bottom
				active: !!cc.topic && cc.topic.controls !== ""
				source: active ? Qt.resolvedUrl("sections/" + cc.topic.controls + ".qml") : ""
				onLoaded: {
					if (cc.topicArg !== null && item.topicArg !== undefined)
						item.topicArg = cc.topicArg;
					cc.topicArg = null;
				}
			}

			Connections {
				target: controls.item
				ignoreUnknownSignals: true
				function onOpenTopic(id, arg) { cc.openTopicWith(id, arg); }
			}

			// ... otherwise its files, so every section is useful from day one.
			FileGroups {
				anchors.top: heading.bottom
				anchors.topMargin: 26
				anchors.left: parent.left
				anchors.right: parent.right
				visible: !!cc.topic && cc.topic.controls === ""
				groups: cc.topic ? cc.topic.groups : []
			}
		}

		// Focus marker for the centre panel (the side panels draw their own).
		Rectangle {
			visible: cc.focusPanel === 1
			anchors.top: parent.top
			anchors.left: left.right
			anchors.right: right.left
			height: 2
			color: Theme.mauve
		}

		HelpOverlay {
			anchors.fill: parent
			visible: cc.helpShown
			bindings: keymap.bindings
		}

		SearchOverlay {
			id: searchBox
			anchors.fill: parent
			visible: cc.searchShown
			onClosed: cc.closeSearch()
			onPicked: (hit, openFile) => cc.openHit(hit, openFile)
		}
	}
}
