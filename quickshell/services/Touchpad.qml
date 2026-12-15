pragma Singleton
// Touchpad on/off (2026-12-16). The state lives in the kernel's per-device
// `inhibited` flag, switched by ~/.config/river/touchpad-toggle.sh (the
// touchpad key). Writing to sysfs raises no event we could watch, so the
// script calls `qs ipc call touchpad refresh` after each switch, and we ask
// it for the state (`status`) rather than finding the sysfs file ourselves.
import Quickshell
import Quickshell.Io
import QtQuick

Singleton {
	id: root

	property bool enabled: true

	function refresh() {
		status.running = true;
	}

	Process {
		id: status
		command: [Quickshell.env("HOME") + "/.config/river/touchpad-toggle.sh", "status"]
		running: true
		stdout: StdioCollector {
			onStreamFinished: {
				const s = text.trim();
				if (s === "on" || s === "off")
					root.enabled = s === "on";
			}
		}
	}

	IpcHandler {
		target: "touchpad"
		function refresh(): void { root.refresh(); }
	}
}
