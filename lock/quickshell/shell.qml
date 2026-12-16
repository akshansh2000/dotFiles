// The lock screen (2026-12-16): a Quickshell config of its own, run as a
// SEPARATE instance by ~/.config/lock/lock.sh only while locked - never part
// of the bar/OSD Quickshell, so restarting or crashing that one can't touch a
// locked session. It exits 0 after a correct password and nothing else does.
//
// Look (chosen from live demos): the wallpaper, pre-blurred by
// lock/blur-wallpaper.sh; date + 24-hour time near the top; a single mauve
// input line low on the screen that grows as you type; wifi + battery icons
// top right (waybar's own scripts, so the same glyphs). The clock sits above
// the wallpaper's black hole and the line below it.
//   wrong password  the line turns red and shakes (the clock stays put)
//   right password  the line shrinks to a point, the clock fades, and the
//                   desktop capture taken when locking (below) fades back in
//                   and un-blurs, so the real windows replace an identical
//                   picture; without a capture the blur clears to the sharp
//                   wallpaper instead. Anything that changed while locked
//                   (bar clock, a playing video) snaps to its current state
//                   at the hand-off - the capture can't be retaken while
//                   locked, since the compositor then shows the lock screen.
//   locking         the reverse: each screen is captured just BEFORE the lock
//                   (a ScreencopyView in a 1x1 transparent layer window - it
//                   needs a window to capture into - then moved onto the lock
//                   surface), so the lock starts as an exact copy of the
//                   desktop that blurs away into the lock screen while the
//                   clock fades in. Kept in memory only, dropped on exit. If
//                   a capture doesn't arrive within 400 ms it locks anyway
//                   and starts from the sharp wallpaper instead.
//
// Typing is kept in one shared buffer (not a TextInput per screen), so every
// output's surface shows the same line whichever one has keyboard focus.
// Backspace deletes, Escape / Ctrl+U clear, an empty Enter is ignored.
//
// Everything outside comes in through the environment from lock.sh:
// THEME_* colours (colors.sh), FONT_SANS_FAMILY, LOCK_WALLPAPER (sharp),
// LOCK_BLUR (blurred; may be missing), LOCK_READY (file to touch once the
// compositor confirms the lock - lock.sh waits for it), LOCK_PAM_DIR/
// LOCK_PAM_CONFIG (default /etc/pam.d + swaylock; tests point them at a
// pam_permit config).
//
// If this process dies while locked, the session STAYS locked (that's the
// protocol): lock.sh restarts it, and falls back to swaylock.
import QtQuick
import QtQuick.Effects
import Quickshell
import Quickshell.Io
import Quickshell.Wayland
import Quickshell.Services.Pam

ShellRoot {
	id: root

	function env(name, fallback) {
		const v = Quickshell.env(name);
		return v && v.length ? v : fallback;
	}
	function hex(name, fallback) { return "#" + env(name, fallback); }

	readonly property color base: hex("THEME_BASE", "1e1e2e")
	readonly property color textC: hex("THEME_TEXT", "cdd6f4")
	readonly property color subC: hex("THEME_SUBTEXT0", "a6adc8")
	readonly property color mauve: hex("THEME_MAUVE", "cba6f7")
	readonly property color red: hex("THEME_RED", "f38ba8")
	readonly property string fontSans: env("FONT_SANS_FAMILY", "Noto Sans")
	readonly property string wallpaper: env("LOCK_WALLPAPER", "")
	readonly property string blurred: env("LOCK_BLUR", "")

	// ---- shared state ----
	property string buffer: ""
	property bool wrong: false
	property bool busy: false        // PAM is checking
	property bool unlocking: false
	property bool unlocked: false
	property real reveal: 1          // 0 = blurred, 1 = sharp (start: sharp, see intro)
	property real shakeX: 0
	property real lineScale: 1
	property real lineOpacity: 1
	property real clockOpacity: 0    // fades in with the intro

	// ---- the intro: capture each screen, then lock ----
	property var shots: ({})         // screen name -> ScreencopyView
	property int captured: 0
	property bool captureGaveUp: false
	property bool introDone: false
	property real shotBlur: 0
	property real shotOpacity: 1
	readonly property bool allCaptured: captured >= Quickshell.screens.length
	readonly property bool readyToLock: allCaptured || captureGaveUp
	onReadyToLockChanged: {
		// With every screen captured, the captures cover everything, so the
		// background under them can already be the blur.
		if (readyToLock && allCaptured) reveal = 0;
		console.info("lock: " + (allCaptured ? "captured all screens" : "capture timed out (" + captured + "/" + Quickshell.screens.length + ")") + ", locking");
	}
	Timer { interval: 400; running: true; onTriggered: root.captureGaveUp = true }
	Variants {
		// LOCK_TEST_NO_CAPTURE=1 skips the capture (tests the fallback intro).
		model: root.env("LOCK_TEST_NO_CAPTURE", "") ? [] : Quickshell.screens
		PanelWindow {
			id: host
			required property var modelData
			screen: modelData
			visible: !root.introDone
			color: "transparent"
			implicitWidth: 1; implicitHeight: 1
			anchors { top: true; left: true }
			exclusionMode: ExclusionMode.Ignore
			WlrLayershell.layer: WlrLayer.Overlay
			WlrLayershell.namespace: "lock-capture"
			ScreencopyView {
				id: view
				width: 1; height: 1
				captureSource: host.modelData
				live: false
				onHasContentChanged: {
					if (!hasContent || root.readyToLock) return;
					const o = root.shots; o[host.modelData.name] = view; root.shots = o;
					root.captured++;
				}
			}
		}
	}

	function submit() {
		if (busy || unlocking || buffer === "") return;
		busy = true;
		console.info("lock: checking the password");
		if (!pam.start()) { busy = false; fail(); }
	}
	function fail() {
		wrong = true;
		wrongAnim.restart();
	}

	PamContext {
		id: pam
		configDirectory: root.env("LOCK_PAM_DIR", "/etc/pam.d")
		config: root.env("LOCK_PAM_CONFIG", "swaylock")
		onResponseRequiredChanged: {
			if (responseRequired) respond(root.buffer);
		}
		onCompleted: result => {
			root.busy = false;
			if (result === PamResult.Success) {
				root.unlocking = true;
				introAnim.stop(); root.introDone = true; root.clockOpacity = 1;
				unlockAnim.restart();
			} else {
				console.info("lock: wrong password (" + PamResult.toString(result) + ")");
				root.fail();
			}
		}
		onError: err => {
			console.warn("lock: PAM error", PamError.toString(err));
			root.busy = false;
			root.fail();
		}
	}

	WlSessionLock {
		id: lock
		locked: root.readyToLock && !root.unlocked
		onSecureChanged: {
			if (secure) {
				const f = root.env("LOCK_READY", "");
				if (f) readyProc.running = true;
				introAnim.start();
			}
		}

		WlSessionLockSurface {
			id: surface
			color: root.base

			Item {
				id: scene
				anchors.fill: parent
				focus: true

				// ---- background ----
				Image {
					id: sharp
					anchors.fill: parent
					source: root.wallpaper ? "file://" + root.wallpaper : ""
					fillMode: Image.PreserveAspectCrop
					sourceSize.width: 1920
					visible: false
				}
				Image {
					id: blur
					anchors.fill: parent
					source: root.blurred ? "file://" + root.blurred : ""
					fillMode: Image.PreserveAspectCrop
				}
				// No pre-blurred file (yet): blur the wallpaper here instead.
				MultiEffect {
					anchors.fill: parent
					source: sharp
					visible: blur.status !== Image.Ready && sharp.status === Image.Ready
					blurEnabled: true; blur: 1.0; blurMax: 64; autoPaddingEnabled: false
				}
				MultiEffect {
					anchors.fill: parent
					source: sharp
					opacity: root.reveal
					visible: root.reveal > 0
				}
				Rectangle { anchors.fill: parent; color: "#000000"; opacity: 0.18 * (1 - root.reveal) }

				// ---- this screen's capture of the desktop (intro only) ----
				Item {
					id: shotBox
					anchors.fill: parent
					visible: shot !== null && root.shotOpacity > 0
					opacity: root.shotOpacity
					layer.enabled: visible
					layer.effect: MultiEffect { blurEnabled: true; blur: root.shotBlur; blurMax: 64; autoPaddingEnabled: false }
					property var shot: surface.screen ? (root.shots[surface.screen.name] ?? null) : null
					onShotChanged: {
						if (!shot) return;
						shot.parent = shotBox;
						shot.width = Qt.binding(() => shotBox.width);
						shot.height = Qt.binding(() => shotBox.height);
					}
				}

				// ---- top right: wifi + battery icons ----
				Row {
					anchors { top: parent.top; right: parent.right; topMargin: 22; rightMargin: 28 }
					spacing: 18
					opacity: root.clockOpacity * (1 - root.reveal)
					Text { text: status.wifi; color: root.textC; font.family: "Symbols Nerd Font"; font.pixelSize: 17 }
					Text { text: status.battery; color: root.textC; font.family: "Symbols Nerd Font"; font.pixelSize: 17 }
				}

				// ---- clock: date at 8% of the height, time tucked under it ----
				Column {
					id: clock
					anchors.horizontalCenter: parent.horizontalCenter
					y: parent.height * 0.08
					spacing: -18
					opacity: root.clockOpacity
					Text {
						anchors.horizontalCenter: parent.horizontalCenter
						color: root.subC; font.family: root.fontSans; font.pixelSize: 26
						text: Qt.formatDate(sysClock.date, "dddd, MMM d")
					}
					Text {
						anchors.horizontalCenter: parent.horizontalCenter
						color: root.textC; font.family: root.fontSans; font.pixelSize: 120; font.weight: Font.Light
						text: Qt.formatTime(sysClock.date, "HH:mm")
					}
				}

				// ---- the input line at 82% of the height ----
				Rectangle {
					anchors.horizontalCenter: parent.horizontalCenter
					y: parent.height * 0.82
					height: 3; radius: 2
					width: Math.min(460, root.buffer.length * 42)
					color: root.wrong ? root.red : root.mauve
					scale: root.lineScale
					opacity: root.lineOpacity * (root.busy ? 0.6 : 1)
					transform: Translate { x: root.shakeX }
					Behavior on width { NumberAnimation { duration: 160; easing.type: Easing.OutCubic } }
				}

				Keys.onPressed: e => {
					e.accepted = true;
					if (root.busy || root.unlocking) return;
					if (e.key === Qt.Key_Return || e.key === Qt.Key_Enter) {
						root.submit();
					} else if (e.key === Qt.Key_Escape || (e.key === Qt.Key_U && (e.modifiers & Qt.ControlModifier))) {
						root.buffer = "";
					} else if (e.key === Qt.Key_Backspace) {
						root.buffer = root.buffer.slice(0, -1);
					} else if (e.text && e.text.length && !(e.modifiers & (Qt.ControlModifier | Qt.AltModifier | Qt.MetaModifier))) {
						if (root.wrong) root.wrong = false;
						root.buffer += e.text;
					}
				}
			}
		}
	}

	SystemClock { id: sysClock; precision: SystemClock.Minutes }

	// wifi + battery glyphs from waybar's scripts: one line each, refreshed
	// every 30 s. battery-status.py keeps printing, so it's stopped after the
	// first line.
	QtObject {
		id: status
		property string wifi: ""
		property string battery: ""
	}
	Process {
		id: wifiProc
		running: true
		command: [Quickshell.env("HOME") + "/.config/waybar/scripts/wifi-status.sh"]
		stdout: SplitParser { onRead: d => { try { status.wifi = JSON.parse(d).text; } catch (e) {} } }
	}
	Process {
		id: batProc
		running: true
		command: [Quickshell.env("HOME") + "/.config/waybar/scripts/battery-status.py"]
		stdout: SplitParser { onRead: d => {
			try { status.battery = JSON.parse(d).text; } catch (e) {}
			batProc.running = false;
		} }
	}
	Timer {
		interval: 30000; repeat: true; running: true
		onTriggered: { wifiProc.running = true; batProc.running = true; }
	}

	Process {
		id: readyProc
		command: ["touch", root.env("LOCK_READY", "/dev/null")]
	}

	// ---- wrong password: red line shakes, then clears ----
	SequentialAnimation {
		id: wrongAnim
		NumberAnimation { target: root; property: "shakeX"; to: -18; duration: 50 }
		NumberAnimation { target: root; property: "shakeX"; to: 16; duration: 70 }
		NumberAnimation { target: root; property: "shakeX"; to: -10; duration: 60 }
		NumberAnimation { target: root; property: "shakeX"; to: 6; duration: 50 }
		NumberAnimation { target: root; property: "shakeX"; to: 0; duration: 50 }
		PauseAnimation { duration: 350 }
		ScriptAction { script: { root.buffer = ""; root.wrong = false; } }
	}

	// ---- locking: the desktop capture blurs + fades away (or, without one,
	// the sharp wallpaper blurs), the clock fades in ----
	SequentialAnimation {
		id: introAnim
		ParallelAnimation {
			NumberAnimation { target: root; property: "shotBlur"; to: 1; duration: 450; easing.type: Easing.InOutCubic }
			NumberAnimation { target: root; property: "shotOpacity"; to: 0; duration: 450; easing.type: Easing.InCubic }
			NumberAnimation { target: root; property: "reveal"; to: 0; duration: 450; easing.type: Easing.InOutCubic }
			NumberAnimation { target: root; property: "clockOpacity"; to: 1; duration: 450; easing.type: Easing.InOutCubic }
		}
		ScriptAction { script: root.introDone = true }
	}

	// ---- right password: line to a point, clock fades, blur clears, unlock ----
	SequentialAnimation {
		id: unlockAnim
		ParallelAnimation {
			SequentialAnimation {
				NumberAnimation { target: root; property: "lineScale"; to: 0.02; duration: 300; easing.type: Easing.InBack }
				NumberAnimation { target: root; property: "lineOpacity"; to: 0; duration: 80 }
			}
			NumberAnimation { target: root; property: "clockOpacity"; to: 0; duration: 420 }
			// Back to the desktop as it was when locking: the capture un-blurs
			// and fades in over the lock screen, so the real windows replace an
			// identical picture. A screen without a capture (plugged in while
			// locked, or capture timed out) gets the sharp wallpaper instead.
			NumberAnimation { target: root; property: "reveal"; to: 1; duration: 420; easing.type: Easing.InOutCubic }
			NumberAnimation { target: root; property: "shotOpacity"; to: 1; duration: 420; easing.type: Easing.OutCubic }
			NumberAnimation { target: root; property: "shotBlur"; to: 0; duration: 420; easing.type: Easing.InOutCubic }
		}
		ScriptAction { script: { root.buffer = ""; root.unlocked = true; } }
		PauseAnimation { duration: 50 }
		ScriptAction { script: Qt.quit() }
	}
}
