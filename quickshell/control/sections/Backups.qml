// Backups (Control centre, 2026-12-08): the daily restic backup to the Mac
// mini's iCloud Drive (docs/backups.md; built by the laptop-backup session).
// Everything comes from scripts/backups-status.py: status.json (written by
// the backup on every step) plus the lock holder (/proc/locks), the Mac's
// live Tailscale state and the log's last runs. No root to read. "Back up
// now" = pkexec control-centre-helper backup-now (sv alarm: snooze starts a
// run at once; the helper never runs restic). Restores stay in a terminal:
// the buttons copy the command. Refreshed every 2 s while a run is going (or
// for a minute after Back up now), every 30 s otherwise, only while shown.
import qs
import qs.services
import "../widgets"
import Quickshell
import Quickshell.Io
import QtQuick

// Taller than the centre, so it scrolls itself (as Storage and Overview do).
Flickable {
	id: bk

	signal openTopic(string id, var arg)
	property var topicArg: null

	readonly property string scripts: Topics.root + "/quickshell/control/scripts/"
	readonly property string helper: "/usr/local/libexec/control-centre-helper"
	readonly property string backupCmd: "/usr/local/libexec/backup/backup"
	readonly property string logPath: "/var/log/backup/current"
	// dev/test hooks only: point the section at fixture files
	readonly property string statusPath: Quickshell.env("CC_BACKUP_STATUS") || "/var/lib/backup/status.json"
	readonly property string lockPath: Quickshell.env("CC_BACKUP_LOCK") || "/run/backup.lock"

	property var info: null
	property string error: ""
	property bool helperHas: false     // the installed helper knows backup-now
	property string actResult: ""
	property color actColor: Theme.subtext0
	property real fastUntil: 0         // poll fast until then (ms), after Back up now
	property string copied: ""         // which copy button just copied

	readonly property var s: info && info.status ? info.status : ({})
	readonly property var ages: info ? info.ages : ({})
	readonly property string bstate: info ? info.state : ""
	// A run is going: the lock is held (settle runs after result=ok, still
	// under the lock), or the file says so and the lock can't be checked.
	readonly property bool busy: !!info && (info.lock_pid > 0 || (info.lock_pid === null && bstate === "running"))
	// No progress for too long: the backup step writes every 30 s, the iCloud
	// wait polls without writing (agreed limits: 5 / 30 min).
	readonly property bool stalled: busy && info.quiet_s !== null
		&& ((s.phase === "backup" && info.quiet_s > 300) || (s.phase === "settle" && info.quiet_s > 1800))
	readonly property var phases: [
		["prefetch", "Mac"], ["snapshot", "snapshot"], ["backup", "upload"],
		["forget", "prune + check"], ["settle", "iCloud"]
	]
	readonly property real macFree: s.mac_free_bytes ?? s.mac_free_bytes_at_finish ?? -1
	// next_run is only rewritten on success: after a failure or skip the
	// service waits 1 h and runs again (or at once on Back up now).
	readonly property bool retrying: !busy && (bstate === "failed" || bstate === "skipped")
	readonly property string retryAt: {
		const f = new Date(s.finished || "");
		return isNaN(f) ? "" : new Date(f.getTime() + 3600000).toISOString();
	}
	// A run prunes (+ restic check) when the last GOOD prune is 6.5+ days old,
	// or there's none yet: last-prune's mtime, touched only on success.
	readonly property string nextPrune: {
		const a = ages.last_prune_file_s;
		if (a === undefined || a >= 6.5 * 86400)
			return "with the next run";
		return "with the first run after " + Qt.formatDateTime(new Date(Date.now() + (6.5 * 86400 - a) * 1000), "d MMM, HH:mm");
	}
	readonly property real retryIn: ages.finished_s === undefined ? NaN : 3600 - ages.finished_s
	readonly property var latest: (s.snapshots || []).length ? s.snapshots[0] : null

	contentHeight: page.implicitHeight + 24
	clip: true
	boundsBehavior: Flickable.StopAtBounds

	// ---- helpers ----
	function size(b: real): string {
		if (b === null || b === undefined || isNaN(b) || b < 0)
			return "—";
		const u = ["B", "KiB", "MiB", "GiB", "TiB"];
		let i = 0;
		while (b >= 1024 && i < u.length - 1) {
			b /= 1024;
			i++;
		}
		return (i >= 2 ? b.toFixed(1) : Math.round(b)) + " " + u[i];
	}

	// 4000 -> "1 h 6 min"; the two biggest units
	function dur(sec: real): string {
		sec = Math.max(0, Math.round(sec));
		const d = Math.floor(sec / 86400), h = Math.floor(sec % 86400 / 3600), m = Math.floor(sec % 3600 / 60);
		if (d)
			return d + " d" + (h ? " " + h + " h" : "");
		if (h)
			return h + " h" + (m ? " " + m + " min" : "");
		if (m)
			return m + " min";
		return sec + " s";
	}

	function ago(key: string): string {
		const a = ages[key + "_s"];
		return a === undefined ? "—" : a < -300 ? "in the future" : a < 60 ? "just now" : dur(a) + " ago";
	}

	function clock(iso: string): string {
		const d = new Date(iso);
		if (!iso || isNaN(d))
			return "—";
		const today = new Date();
		return d.toDateString() === today.toDateString() ? Qt.formatDateTime(d, "HH:mm")
			: Qt.formatDateTime(d, "d MMM, HH:mm");
	}

	function stateColor(st: string): color {
		switch (st) {
		case "ok": return Theme.green;
		case "running": return Theme.blue;
		case "failed": return Theme.red;
		case "skipped": return Theme.yellow;
		case "interrupted": return Theme.peach;
		default: return Theme.overlay0;
		}
	}

	function freeColor(b: real): color {
		return b < 0 ? Theme.text : b < 10e9 ? Theme.red : b < 20e9 ? Theme.yellow : Theme.text;
	}

	function refresh() {
		if (!reader.running)
			reader.running = true;
	}

	function backupNow() {
		actResult = "waiting for the password dialog…";
		actColor = Theme.subtext0;
		job.exec(["sh", "-c", 'pkexec "$1" backup-now 2>&1', "sh", helper]);
	}

	function copy(key: string, text: string) {
		Quickshell.execDetached(["wl-copy", text]);
		copied = key;
		uncopy.restart();
	}

	function restoreCmd(snap: string): string {
		return "sudo " + backupCmd + " restore " + snap + " " + Quickshell.env("HOME") + "/PATH /tmp/restore";
	}

	// ---- processes ----
	Process {
		id: reader
		running: true
		command: ["python3", "-I", bk.scripts + "backups-status.py", "--status", bk.statusPath, "--lock", bk.lockPath]
		stdout: StdioCollector {
			onStreamFinished: {
				if (text.trim() === "")
					return;
				try {
					bk.info = JSON.parse(text);
					bk.error = "";
				} catch (e) {
					bk.error = "backups-status.py gave unreadable output";
				}
			}
		}
		stderr: StdioCollector { id: readerErr }
		onExited: code => {
			if (code !== 0)
				bk.error = "backups-status.py failed (exit " + code + "): " + readerErr.text.trim().split("\n").pop();
		}
	}

	// Older helper installs don't have backup-now: then it's a command to copy.
	Process {
		running: true
		command: ["grep", "-q", "^backup-now)", bk.helper]
		onExited: code => bk.helperHas = code === 0
	}

	Process {
		id: job
		stdout: StdioCollector { id: jobOut }
		onExited: code => {
			// pkexec: 126 = dialog dismissed / not authorised, 127 = not authorised
			if (code === 126 || code === 127) {
				bk.actResult = "cancelled";
				bk.actColor = Theme.overlay0;
			} else if (code !== 0) {
				bk.actResult = "failed (exit " + code + "): " + jobOut.text.trim().split("\n").pop();
				bk.actColor = Theme.red;
			} else {
				bk.actResult = "asked the service to start a run";
				bk.actColor = Theme.green;
				bk.fastUntil = Date.now() + 60000;
			}
			bk.refresh();
		}
	}

	Timer {
		interval: bk.busy || Date.now() < bk.fastUntil ? 2000 : 30000
		repeat: true
		running: !!bk.Window.window && bk.Window.window.visible
		onTriggered: {
			if (bk.fastUntil && Date.now() >= bk.fastUntil)
				bk.fastUntil = 0;
			bk.refresh();
		}
	}

	Timer {
		id: uncopy
		interval: 1500
		onTriggered: bk.copied = ""
	}

	Connections {
		target: Topics
		function onReloadsChanged() { bk.refresh(); }
	}

	// ---- components ----
	component Command: Text {
		color: Theme.overlay0
		font.family: "monospace"
		font.pixelSize: 11
		width: parent.width
		wrapMode: Text.WrapAnywhere
	}

	component Line: Text {
		color: Theme.subtext0
		font.family: Theme.fontSans
		font.pixelSize: 13
		width: parent.width
		wrapMode: Text.WrapAtWordBoundaryOrAnywhere
	}

	component Stat: Rectangle {
		property string label
		property string value
		property string sub: ""
		property color valueColor: Theme.text
		width: Math.max(140, col.implicitWidth + 20)   // 10 px margin each side; long values widen the card
		height: sub ? 80 : 64
		radius: 8
		color: Theme.mantle
		Column {
			id: col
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
			Text {
				visible: sub !== ""
				text: sub
				color: Theme.overlay0
				font.family: Theme.fontSans
				font.pixelSize: 11
			}
		}
	}

	component Bar: Rectangle {
		property real fraction: 0
		property color fill: Theme.blue
		height: 8
		radius: 4
		color: Theme.surface0
		Rectangle {
			width: Math.max(0, Math.min(1, parent.fraction)) * parent.width
			height: parent.height
			radius: parent.radius
			color: parent.fill
		}
	}

	// label / value pairs, two columns
	component Facts: Grid {
		id: fg
		property var rows: []     // [label, value, color]
		columns: 2
		columnSpacing: 18
		rowSpacing: 6
		Repeater {
			model: fg.rows.length * 2
			delegate: Text {
				required property int index
				readonly property var r: fg.rows[Math.floor(index / 2)]
				text: index % 2 === 0 ? r[0] : r[1]
				color: index % 2 === 0 ? Theme.overlay0 : (r[2] || Theme.text)
				font.family: Theme.fontSans
				font.pixelSize: 13
				width: index % 2 === 0 ? 120 : page.width - 138
				wrapMode: Text.WrapAtWordBoundaryOrAnywhere
			}
		}
	}

	Column {
		id: page
		width: bk.width - 14     // room for the scroll marker
		spacing: 26

		// ---- state + actions ----
		Column {
			width: parent.width
			spacing: 10

			Row {
				spacing: 12
				Rectangle {
					readonly property string label: bk.stalled ? "stalled" : bk.busy ? "running" : bk.bstate || "…"
					anchors.verticalCenter: parent.verticalCenter
					width: pill.implicitWidth + 22
					height: 26
					radius: 13
					color: bk.stateColor(bk.stalled ? "interrupted" : bk.busy ? "running" : bk.bstate)
					Text {
						id: pill
						anchors.centerIn: parent
						text: parent.label
						color: Theme.crust
						font.family: Theme.fontSans
						font.pixelSize: 13
						font.bold: true
					}
				}
				Text {
					anchors.verticalCenter: parent.verticalCenter
					text: !bk.info ? "reading…"
						: bk.busy ? (bk.s.phase === "settle" ? "backed up, waiting for iCloud" : "backing up, started " + bk.ago("started"))
						: bk.bstate === "never" ? "no backup has run yet"
						: "last backup " + bk.ago("last_ok")
					color: Theme.text
					font.family: Theme.fontSans
					font.pixelSize: 15
				}
			}

			// What went wrong, in the state's colour.
			Line {
				visible: !!bk.info && !bk.busy && ["failed", "skipped", "interrupted"].includes(bk.bstate)
				color: bk.stateColor(bk.bstate)
				text: bk.bstate === "interrupted"
					? "The run that started " + bk.ago("started") + " stopped without finishing (nothing holds the lock), in phase " + (bk.s.phase || "?") + ". The next one is due " + bk.clock(bk.info.next_run) + "."
					: (bk.bstate === "skipped" ? "Skipped: " : "Failed: ") + (bk.s.error || "no error text") + "  ·  retries ≈ " + bk.clock(bk.retryAt) + " (or now, with Back up now)"
			}
			Line {
				visible: !!bk.s.last_prune && bk.s.last_prune.result === "failed"
				color: Theme.yellow
				text: "The weekly prune failed " + bk.clock(bk.s.last_prune ? bk.s.last_prune.at : "")
					+ " (the backup itself was saved): " + (bk.s.last_prune ? bk.s.last_prune.error || "no error text" : "")
					+ "  ·  old snapshots pile up until it works; it retries with the next daily run"
			}
			Line {
				visible: (bk.ages.last_ok_s ?? 0) < -300
				color: Theme.red
				text: "The last backup's time is in the future: the clock is (or was) wrong, e.g. the RTC reset after the battery ran flat."
			}
			Line {
				visible: bk.stalled
				color: Theme.peach
				text: "No progress for " + bk.dur(bk.info ? bk.info.quiet_s : 0) + " in phase " + bk.s.phase
					+ (bk.s.phase === "settle" ? " (the iCloud wait gives up after 2 h)." : ". The log may say why.")
			}
			Line {
				visible: !!bk.info && !bk.busy && !bk.info.waiting && bk.bstate !== "never"
				color: Theme.red
				text: "snooze isn't running, so no backup is scheduled: is the service up? (sudo sv status backup)"
			}
			Line {
				visible: bk.error !== "" || (!!bk.info && bk.info.error !== "")
				color: Theme.red
				text: bk.error || (bk.info ? bk.info.error : "")
			}

			Flow {
				width: parent.width
				spacing: 10
				MochaButton {
					text: bk.busy ? "Running…" : "Back up now"
					enabled: bk.helperHas && !bk.busy && !job.running && !!bk.info
					onClicked: bk.backupNow()
				}
				MochaButton {
					text: "Show log"
					onClicked: bk.openTopic("login-logs", { path: bk.logPath })
				}
				MochaButton {
					text: bk.copied === "restore" ? "Copied" : "Copy restore command"
					onClicked: bk.copy("restore", bk.restoreCmd("latest"))
				}
				MochaButton {
					text: reader.running ? "Reading…" : "Refresh"
					enabled: !reader.running
					onClicked: bk.refresh()
				}
			}
			Line {
				visible: bk.actResult !== ""
				color: bk.actColor
				text: bk.actResult + "   ·   pkexec " + bk.helper + " backup-now"
			}
			Line {
				visible: !bk.helperHas
				color: Theme.overlay0
				text: "Back up now needs the updated root helper: ~/.config/system/install.sh usr/local/libexec/control-centre-helper  ·  meanwhile: sudo sv alarm backup"
			}
		}

		// ---- the run in progress ----
		Column {
			visible: bk.busy
			width: parent.width
			spacing: 10

			Caption { text: "This run" }

			// The steps; prune + check only runs weekly (last good prune 6.5+ days old), so it may be skipped.
			Row {
				spacing: 6
				Repeater {
					model: bk.phases
					delegate: Rectangle {
						required property var modelData
						required property int index
						readonly property int at: bk.phases.findIndex(p => p[0] === bk.s.phase)
						readonly property bool current: modelData[0] === bk.s.phase
						readonly property bool past: at > index
						width: lbl.implicitWidth + 20
						height: 24
						radius: 12
						color: current ? Theme.blue : "transparent"
						border.width: current ? 0 : 1
						border.color: past ? Theme.green : Theme.surface1
						Text {
							id: lbl
							anchors.centerIn: parent
							text: parent.modelData[1]
							color: parent.current ? Theme.crust : parent.past ? Theme.green : Theme.overlay0
							font.family: Theme.fontSans
							font.pixelSize: 12
						}
					}
				}
			}

			Bar {
				visible: !!bk.s.progress && bk.s.phase === "backup"
				width: parent.width
				fraction: bk.s.progress ? bk.s.progress.percent : 0
				fill: bk.stalled ? Theme.peach : Theme.blue
			}
			Line {
				text: {
					const p = bk.s.progress;
					switch (bk.s.phase) {
					case "start": return "starting";
					case "prefetch": return "checking the Mac and fetching the repository's metadata from iCloud";
					case "snapshot": return "taking a read-only btrfs snapshot of /";
					case "backup": return p ? Math.round(100 * p.percent) + " %  ·  " + bk.size(p.bytes_done) + " of " + bk.size(p.bytes_total)
						+ (p.eta_s ? "  ·  about " + bk.dur(p.eta_s) + " left" : "") : "reading files";
					case "forget": return "weekly: forget old snapshots, prune, restic check";
					case "settle": return "waiting for iCloud to upload " + (bk.s.icloud_pending_at_finish ?? "the new") + " file(s), then freeing the Mac's copy (usually about a minute)";
					default: return bk.s.phase || "";
					}
				}
			}
			Command {
				text: "updated " + bk.ago("updated") + "  ·  lock held by pid " + (bk.info ? bk.info.lock_pid : "?")
			}
		}

		// ---- at a glance ----
		Flow {
			visible: !!bk.info && bk.bstate !== "never"
			width: parent.width
			spacing: 10
			Stat {
				label: "Last backup"
				value: bk.ago("last_ok")
				sub: bk.clock(bk.s.last_ok)
				valueColor: (bk.ages.last_ok_s ?? 1e9) > 48 * 3600 || (bk.ages.last_ok_s ?? 0) < -300 ? Theme.red : Theme.text
			}
			Stat {
				label: bk.retrying ? "Retry" : "Next run"
				value: bk.retrying ? "≈ " + bk.clock(bk.retryAt) : bk.clock(bk.info ? bk.info.next_run : "")
				sub: bk.retrying ? (bk.retryIn > 0 ? "in about " + bk.dur(bk.retryIn) : "due now")
					: bk.ages.next_in_s === undefined ? "" : bk.ages.next_in_s > 0 ? "in " + bk.dur(bk.ages.next_in_s) : "due (runs on wake)"
			}
			Stat {
				label: "Snapshots"
				value: String(bk.s.snapshot_count ?? "—")
				sub: "keeps 7 d · 4 w · 12 m"
			}
			Stat {
				label: "In iCloud"
				value: bk.size(bk.s.repo_size)
				sub: bk.latest && bk.latest.size ? "for " + bk.size(bk.latest.size) + " of files" : ""
			}
			Stat {
				visible: bk.bstate === "ok"   // per-run fields: cleared at each run's start
				label: "Last run added"
				value: bk.size(bk.s.bytes_added)
				sub: (bk.s.files_new ?? 0) + " new · " + (bk.s.files_changed ?? 0) + " changed"
			}
		}

		// ---- Mac + iCloud ----
		Column {
			visible: !!bk.info
			width: parent.width
			spacing: 10
			Caption { text: "Mac mini + iCloud" }
			Facts {
				readonly property var m: bk.info ? bk.info.mac : ({})
				rows: [
					["Mac now", m.online === true ? "online  ·  " + m.host
						: m.online === false ? "offline (Tailscale)  ·  " + m.host + "  ·  a run now would fail and retry in 1 h"
						: (m.error || "unknown"),
						m.online === true ? Theme.green : m.online === false ? Theme.red : Theme.yellow],
					["iCloud", bk.busy && bk.s.phase === "settle" ? "uploading " + (bk.s.icloud_pending_at_finish ?? "the new") + " file(s) now"
						: bk.s.icloud_error ? "the wait timed out: " + bk.s.icloud_error
						: bk.s.icloud_pending === 0 ? "everything uploaded  ·  " + bk.clock(bk.s.icloud_synced_at)
						: bk.s.icloud_pending > 0 ? bk.s.icloud_pending + " file(s) not uploaded yet (when last checked, during a run)"
						: "not known yet",
						bk.s.icloud_error ? Theme.red : bk.s.icloud_pending > 0 ? Theme.yellow : Theme.text],
					["Mac free", bk.size(bk.macFree) + (bk.s.icloud_synced_at ? "  ·  as of " + bk.clock(bk.s.icloud_synced_at) : "") + (bk.macFree >= 0 && bk.macFree < 10e9 ? "  ·  under 10 GB: runs fail until there's room"
						: bk.macFree >= 0 && bk.macFree < 20e9 ? "  ·  getting low (runs need 10 GB)" : ""),
						bk.freeColor(bk.macFree)],
					["Last prune", (!bk.s.last_prune ? "not run yet"
						: bk.s.last_prune.result === "ok" ? "ok  ·  " + bk.clock(bk.s.last_prune.at)
						: "FAILED  ·  " + bk.clock(bk.s.last_prune.at) + "  ·  " + (bk.s.last_prune.error || ""))
						+ "  ·  next: " + bk.nextPrune,
						bk.s.last_prune && bk.s.last_prune.result !== "ok" ? Theme.yellow : Theme.text],
					["Last integrity", !bk.s.last_integrity_check ? "not run yet (restic check runs with the weekly prune)"
						: bk.s.last_integrity_check.result === "ok" ? "ok  ·  " + bk.clock(bk.s.last_integrity_check.at)
						: "FAILED  ·  " + bk.clock(bk.s.last_integrity_check.at) + "  ·  " + (bk.s.last_integrity_check.error || ""),
						bk.s.last_integrity_check && bk.s.last_integrity_check.result !== "ok" ? Theme.red : Theme.text]
				]
			}
			Command { text: "tailscale status --json  ·  Mac and iCloud state: from the last run (refreshed during runs only)" }
		}

		// ---- snapshots ----
		Column {
			visible: (bk.s.snapshots || []).length > 0
			width: parent.width
			spacing: 6
			Caption { text: "Snapshots  ·  click one to copy its restore command" }
			Repeater {
				model: bk.s.snapshots || []
				delegate: Rectangle {
					id: srow
					required property var modelData
					readonly property string short: modelData.id.slice(0, 8)
					width: page.width
					height: 30
					radius: 6
					color: sma.containsMouse ? Theme.surface0 : "transparent"
					Row {
						anchors.verticalCenter: parent.verticalCenter
						x: 8
						spacing: 16
						Text {
							width: 120
							text: bk.clock(srow.modelData.time)
							color: Theme.text
							font.family: Theme.fontSans
							font.pixelSize: 13
						}
						Text {
							width: 80
							text: srow.short
							color: Theme.subtext0
							font.family: "monospace"
							font.pixelSize: 13
						}
						Text {
							width: 90
							text: bk.size(srow.modelData.size)
							color: Theme.subtext0
							font.family: Theme.fontSans
							font.pixelSize: 13
						}
						Text {
							text: bk.copied === srow.short ? "copied" : sma.containsMouse ? "copy restore command" : ""
							color: Theme.mauve
							font.family: Theme.fontSans
							font.pixelSize: 12
						}
					}
					MouseArea {
						id: sma
						anchors.fill: parent
						hoverEnabled: true
						cursorShape: Qt.PointingHandCursor
						onClicked: bk.copy(srow.short, bk.restoreCmd(srow.short))
					}
				}
			}
			Command { text: bk.restoreCmd("SNAPSHOT") + "\n(restores into /tmp/restore + the full path; that folder is root-only)" }
		}

		// ---- recent runs (the log) ----
		Column {
			visible: !!bk.info && bk.info.runs.length > 0
			width: parent.width
			spacing: 6
			Caption { text: "Recent runs" }
			Repeater {
				model: bk.info ? bk.info.runs : []
				delegate: Row {
					required property var modelData
					readonly property string kind: (modelData.text.match(/^backup: (ok|failed|skipped)/) || ["", ""])[1]
					spacing: 16
					Text {
						width: 120
						text: bk.clock(new Date(modelData.time * 1000).toISOString())
						color: Theme.text
						font.family: Theme.fontSans
						font.pixelSize: 13
					}
					Text {
						width: page.width - 140
						text: modelData.text.replace(/^backup: /, "")
						color: kind === "ok" ? Theme.subtext0 : kind === "failed" ? Theme.red : kind === "skipped" ? Theme.yellow : Theme.overlay0
						font.family: "monospace"
						font.pixelSize: 12
						elide: Text.ElideRight
					}
				}
			}
			Command { text: bk.logPath + "  (svlogd, UTC in the file)" }
		}

		Command {
			text: "python3 -I " + bk.scripts.replace(Quickshell.env("HOME"), "~") + "backups-status.py   ·   " + bk.statusPath + "   ·   " + bk.lockPath
		}
	}

	// Scroll position marker, only when there's something to scroll.
	Rectangle {
		visible: bk.contentHeight > bk.height
		x: bk.width - 6
		y: bk.contentY + bk.height * bk.visibleArea.yPosition
		width: 4
		height: Math.max(30, bk.height * bk.visibleArea.heightRatio)
		radius: 2
		color: Theme.surface1
	}
}
