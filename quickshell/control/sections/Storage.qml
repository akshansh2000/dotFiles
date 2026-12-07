// Storage (Control centre, 2026-12-03): READ-ONLY by the user's choice (tier
// A). The disk's partitions, space per mounted filesystem and swap, the btrfs
// allocation, the NVMe's own facts, and - on a click only - the biggest
// folders in ~. Facts come from scripts/storage-info.py (lsblk, findmnt,
// /proc/swaps, `btrfs filesystem usage -b`, sysfs; no root), the folders from
// scripts/storage-du.py (du, ~10 s, cached). Refreshed on load, on `r`, every
// 10 s while the window is visible (the temperature moves), and on Refresh.
// See docs/storage.md.
import qs
import qs.services
import "../widgets"
import Quickshell
import Quickshell.Io
import QtQuick

// The centre panel doesn't scroll and this section is taller than it, so it
// scrolls itself: as tall as what's left of the centre below the heading
// (the Loader's parent is the centre; the Loader sits at y) - as Overview does.
Flickable {
	id: st

	readonly property string scripts: Topics.root + "/quickshell/control/scripts/"
	readonly property string home: Quickshell.env("HOME")
	readonly property string openPath: Topics.root + "/quickshell/control/open-path.sh"

	property var info: null
	property string infoError: ""
	property var du: ({ entries: [] })

	// Shortcuts into `info` (null-safe for the first frames).
	readonly property var disk: info ? (info.disks || []).find(d => (d.parts || []).length > 0) ?? null : null
	readonly property var fs: info && info.btrfs && info.btrfs.length ? info.btrfs[0] : null
	readonly property var rootMount: info ? (info.mounts || []).find(m => m.target === "/") ?? null : null
	readonly property var nv: info && info.nvme && info.nvme.length ? info.nvme[0] : null
	readonly property var temp: nv && nv.temps.length ? nv.temps[0] : null
	readonly property real swapSize: info ? info.swaps.reduce((a, s) => a + s.size, 0) : 0
	readonly property real swapUsed: info ? info.swaps.reduce((a, s) => a + s.used, 0) : 0
	readonly property int errorCount: fs && fs.errors ? Object.values(fs.errors).reduce((a, b) => a + b, 0) : -1

	contentHeight: page.implicitHeight + 24
	clip: true
	boundsBehavior: Flickable.StopAtBounds

	// ---- helpers ----
	function size(b: real): string {
		if (b === null || b === undefined || isNaN(b))
			return "—";
		const u = ["B", "KiB", "MiB", "GiB", "TiB"];
		let i = 0;
		while (b >= 1024 && i < u.length - 1) {
			b /= 1024;
			i++;
		}
		return (i >= 3 ? b.toFixed(1) : Math.round(b)) + " " + u[i];
	}

	function pct(used: real, total: real): int {
		return total > 0 ? Math.round(100 * used / total) : -1;
	}

	// Space warnings: yellow from 80 %, red from 90 %.
	function fillColor(p: real): color {
		return p >= 90 ? Theme.red : p >= 80 ? Theme.yellow : Theme.mauve;
	}

	function fsColor(t: string): color {
		switch (t) {
		case "btrfs": return Theme.mauve;
		case "ntfs": case "ntfs3": return Theme.blue;
		case "vfat": case "exfat": return Theme.green;
		case "swap": return Theme.peach;
		case "ext4": case "xfs": return Theme.yellow;
		case "": return Theme.surface1;   // no filesystem (Microsoft reserved)
		default: return Theme.subtext0;
		}
	}

	// DUP / RAID1 keep 2 copies on disk, RAID1C3 3, ...: the disk space a
	// btrfs profile's chunks take is its size times this.
	function copies(profile: string): int {
		const p = profile.toUpperCase();
		return p === "DUP" || p === "RAID1" || p === "RAID10" ? 2 : p === "RAID1C3" ? 3 : p === "RAID1C4" ? 4 : 1;
	}

	function shortHome(p: string): string {
		return p.startsWith(home) ? "~" + p.slice(home.length) : p;
	}

	function when(iso: string): string {
		const d = new Date(iso);
		return isNaN(d) ? iso : Qt.formatDateTime(d, "d MMM, HH:mm");
	}

	function refresh() {
		if (!infoProc.running)
			infoProc.running = true;
	}

	// ---- processes ----
	Process {
		id: infoProc
		running: true
		command: ["python3", "-I", st.scripts + "storage-info.py"]
		stdout: StdioCollector {
			onStreamFinished: {
				try {
					st.info = JSON.parse(text);
					st.infoError = "";
				} catch (e) {
					st.infoError = "storage-info.py gave no usable output";
				}
			}
		}
		stderr: StdioCollector {
			onStreamFinished: if (text.trim() !== "") st.infoError = text.trim().split("\n").pop()
		}
	}

	// The last scan, so the list shows at once; a new scan only on a click.
	Process {
		id: duCached
		running: true
		command: ["python3", "-I", st.scripts + "storage-du.py", "--cached"]
		stdout: StdioCollector {
			onStreamFinished: {
				try {
					// a scan may have finished first (it can't really: ~10 s vs ~50 ms)
					const d = JSON.parse(text);
					if (!st.du.time || (d.time && d.time > st.du.time)) st.du = d;
				} catch (e) {}
			}
		}
	}

	// If the section is left mid-scan, this Process (and du) goes with it and
	// the cache keeps the previous result.
	Process {
		id: duScan
		command: ["python3", "-I", st.scripts + "storage-du.py"]
		stdout: StdioCollector {
			onStreamFinished: {
				try {
					st.du = JSON.parse(text);
				} catch (e) {
					st.du = { entries: [], error: "storage-du.py gave no usable output" };
				}
			}
		}
	}

	Connections {
		target: Topics
		function onReloadsChanged() { st.refresh(); }
	}

	// Only while this section is loaded AND the window is on screen (the
	// window is hidden, not destroyed, so the Loader stays loaded).
	Timer {
		interval: 10000
		repeat: true
		running: !!st.Window.window && st.Window.window.visible
		onTriggered: st.refresh()
	}

	// ---- components ----
	component Command: Text {
		color: Theme.overlay0
		font.family: "monospace"
		font.pixelSize: 11
		width: parent.width
		wrapMode: Text.WrapAnywhere
	}

	component Calm: Text {
		color: Theme.overlay0
		font.family: Theme.fontSans
		font.pixelSize: 13
		width: parent.width
		wrapMode: Text.WrapAtWordBoundaryOrAnywhere
	}

	component Stat: Rectangle {
		property string label
		property string value
		property color valueColor: Theme.text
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
				color: valueColor
				font.family: Theme.fontSans
				font.pixelSize: 17
			}
		}
	}

	component Bar: Rectangle {
		property real fraction: 0
		property color fill: Theme.mauve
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

	// A clickable path: opens like a file entry (yazi for a folder).
	component PathLink: Text {
		id: pl
		property string target: ""
		property color idle: Theme.text
		color: ma.containsMouse && target !== "" ? Theme.mauve : idle
		font.underline: ma.containsMouse && target !== ""
		font.family: "monospace"
		font.pixelSize: 13
		elide: Text.ElideRight
		MouseArea {
			id: ma
			anchors.fill: parent
			enabled: pl.target !== ""
			hoverEnabled: true
			cursorShape: Qt.PointingHandCursor
			onClicked: Quickshell.execDetached([st.openPath, pl.target])
		}
	}

	component Cell: Text {
		color: Theme.text
		font.family: Theme.fontSans
		font.pixelSize: 13
		elide: Text.ElideRight
	}

	Column {
		id: page
		width: st.width - 14     // room for the scroll marker
		spacing: 28

		// ---- at a glance ----
		Column {
			width: parent.width
			spacing: 10

			Row {
				spacing: 12
				MochaButton {
					text: infoProc.running ? "Reading…" : "Refresh"
					enabled: !infoProc.running
					onClicked: st.refresh()
				}
				Text {
					anchors.verticalCenter: parent.verticalCenter
					visible: st.infoError !== ""
					text: st.infoError
					color: Theme.red
					font.family: Theme.fontSans
					font.pixelSize: 13
				}
			}

			Flow {
				visible: !!st.info
				width: parent.width
				spacing: 10
				Stat {
					readonly property int p: st.rootMount ? st.pct(st.rootMount.used, st.rootMount.size) : -1
					label: "Root used"
					value: p >= 0 ? p + "%" : "—"
					valueColor: p >= 80 ? st.fillColor(p) : Theme.text
				}
				Stat { label: "Root free"; value: st.rootMount ? st.size(st.rootMount.avail) : "—" }
				Stat {
					label: "Swap used"
					value: st.swapSize > 0 ? st.size(st.swapUsed) : "none"
				}
				Stat {
					label: "NVMe temp"
					value: st.temp ? st.temp.c.toFixed(1) + " °C" : "—"
					valueColor: !st.temp ? Theme.text
						: (st.temp.max && st.temp.c >= st.temp.max) ? Theme.red
						: (st.temp.max && st.temp.c >= st.temp.max - 15) ? Theme.yellow : Theme.text
				}
				Stat {
					label: "btrfs errors"
					value: st.errorCount >= 0 ? String(st.errorCount) : "—"
					valueColor: st.errorCount > 0 ? Theme.red : st.errorCount === 0 ? Theme.green : Theme.text
				}
			}

			Command {
				visible: !!st.nv
				wrapMode: Text.WrapAtWordBoundaryOrAnywhere
				text: st.nv ? [st.nv.model, "firmware " + st.nv.firmware, st.nv.link,
					st.disk ? st.size(st.disk.size) : ""].filter(s => s.trim() !== "").join("  ·  ")
					+ (st.temp && st.temp.max ? "  ·  warn " + st.temp.max.toFixed(0) + " °C, crit " + (st.temp.crit || 0).toFixed(0) + " °C" : "")
					: ""
			}
			Calm {
				visible: !!st.info && !st.info.smartctl
				text: "SMART health and wear need smartmontools, which isn't installed (xbps-install smartmontools; smartctl -a /dev/nvme0 then wants root)."
			}
			Repeater {
				model: st.info ? st.info.notes : []
				delegate: Calm {
					required property string modelData
					text: modelData
					color: Theme.yellow
				}
			}
		}

		// ---- partitions ----
		Column {
			id: partsBox
			visible: !!st.disk
			width: parent.width
			spacing: 10

			property string hovered: ""   // a partition's name, from the bar or the table

			Caption { text: "Partitions  " + (st.disk ? st.disk.path + "  " + st.size(st.disk.size) : "") }

			// Proportional to size, but every partition at least 4 px wide so
			// the 16 MiB one still shows: the minimums come off the top first.
			Item {
				id: map
				readonly property var parts: st.disk ? st.disk.parts : []
				readonly property int minW: 4
				readonly property int gap: 2
				readonly property real total: parts.reduce((a, p) => a + p.size, 0)
				readonly property real spare: width - parts.length * minW - (parts.length - 1) * gap
				width: parent.width
				height: 28

				Row {
					spacing: map.gap
					Repeater {
						model: map.parts
						delegate: Rectangle {
							id: seg
							required property var modelData
							width: map.minW + (map.total > 0 ? map.spare * modelData.size / map.total : 0)
							height: map.height
							radius: 4
							color: modelData.gap ? "transparent" : st.fsColor(modelData.fstype)
							border.width: modelData.gap ? 1 : (partsBox.hovered === modelData.name ? 2 : 0)
							border.color: modelData.gap ? Theme.surface1 : Theme.text
							opacity: modelData.gap || modelData.mounts.length ? 1 : 0.55

							Text {
								anchors.centerIn: parent
								visible: implicitWidth + 12 < parent.width
								text: seg.modelData.gap ? "free " + st.size(seg.modelData.size)
									: (seg.modelData.label || seg.modelData.fstype) + "  " + st.size(seg.modelData.size)
								color: seg.modelData.gap ? Theme.overlay0 : Theme.crust
								font.family: Theme.fontSans
								font.pixelSize: 12
								font.bold: true
							}
							MouseArea {
								anchors.fill: parent
								hoverEnabled: true
								onContainsMouseChanged: partsBox.hovered = containsMouse && !seg.modelData.gap ? seg.modelData.name : ""
							}
						}
					}
				}
			}

			// The table: a row per partition, its label and type on a second
			// line (so it fits the narrow centre too). Faded = not mounted.
			Column {
				id: table
				width: parent.width
				spacing: 2
				readonly property var cols: [44, 50, 80, 0, 44]   // 0 = the rest
				readonly property real flex: width - 16 - cols.reduce((a, b) => a + b, 0) - 4 * 10

				Row {
					spacing: 10
					leftPadding: 16
					Repeater {
						model: ["Part", "FS", "Size", "Mounted", "Used"]
						delegate: Caption {
							required property string modelData
							required property int index
							width: table.cols[index] || table.flex
							text: modelData
						}
					}
				}

				Repeater {
					model: st.disk ? st.disk.parts.filter(p => !p.gap) : []
					delegate: Rectangle {
						id: prow
						required property var modelData
						readonly property int used: st.pct(modelData.used, modelData.fssize)
						readonly property bool hot: partsBox.hovered === modelData.name
						width: table.width
						height: 44
						radius: 4
						color: hot ? Theme.surface0 : "transparent"
						opacity: modelData.mounts.length ? 1 : 0.6

						HoverHandler {
							onHoveredChanged: if (hovered) partsBox.hovered = prow.modelData.name;
								else if (partsBox.hovered === prow.modelData.name) partsBox.hovered = ""
						}

						Rectangle {
							x: 0
							width: 6
							height: 30
							radius: 2
							anchors.verticalCenter: parent.verticalCenter
							color: st.fsColor(prow.modelData.fstype)
						}
						Column {
							x: 16
							anchors.verticalCenter: parent.verticalCenter
							spacing: 2
							Row {
								spacing: 10
								// "p5" - the disk's name is in the caption above
								Cell {
									width: table.cols[0]
									text: prow.modelData.name.replace(st.disk.name, "")
									font.family: "monospace"
								}
								Cell { width: table.cols[1]; text: prow.modelData.fstype || "—"; color: Theme.subtext0 }
								Cell { width: table.cols[2]; text: st.size(prow.modelData.size) }
								PathLink {
									width: table.flex
									text: prow.modelData.mounts.join(", ") || "not mounted"
									idle: prow.modelData.mounts.length ? Theme.text : Theme.overlay0
									target: prow.modelData.mounts.length && prow.modelData.mounts[0].startsWith("/") ? prow.modelData.mounts[0] : ""
								}
								Cell {
									width: table.cols[4]
									text: prow.used >= 0 ? prow.used + "%" : "—"
									color: prow.used >= 80 ? st.fillColor(prow.used) : Theme.text
								}
							}
							Text {
								width: table.width - 16
								text: [prow.modelData.label, prow.modelData.parttype].filter(s => s).join("  ·  ") || "—"
								color: Theme.overlay0
								font.family: Theme.fontSans
								font.pixelSize: 12
								elide: Text.ElideRight
							}
						}
					}
				}
			}
			Command { text: "lsblk -o NAME,FSTYPE,LABEL,PARTTYPENAME,SIZE,MOUNTPOINTS,FSUSE%" }
		}

		// ---- space per filesystem ----
		Column {
			visible: !!st.info
			width: parent.width
			spacing: 12

			Caption { text: "Space" }

			Repeater {
				model: st.info ? st.info.mounts.map(m => ({
					target: m.target, used: m.used, size: m.size, avail: m.avail,
					what: m.fstype + "  " + (m.target === "/tmp" && m.fstype === "tmpfs" ? "in RAM" : m.source)
				})).concat(st.info.swaps.map(s => ({
					target: "swap", used: s.used, size: s.size, avail: s.size - s.used,
					what: s.type + "  " + s.device
				}))) : []
				delegate: Row {
					id: mrow
					required property var modelData
					readonly property int p: st.pct(modelData.used, modelData.size)
					width: parent.width
					spacing: 14

					PathLink {
						width: 110
						anchors.verticalCenter: parent.verticalCenter
						text: mrow.modelData.target
						target: mrow.modelData.target.startsWith("/") ? mrow.modelData.target : ""
					}
					Column {
						width: parent.width - 124
						spacing: 5
						Bar {
							width: parent.width
							fraction: mrow.modelData.size > 0 ? mrow.modelData.used / mrow.modelData.size : 0
							fill: st.fillColor(mrow.p)
						}
						Text {
							text: st.size(mrow.modelData.used) + " of " + st.size(mrow.modelData.size)
								+ " used (" + Math.max(mrow.p, 0) + "%)  ·  " + st.size(mrow.modelData.avail) + " free"
								+ "  ·  " + mrow.modelData.what
							width: parent.width
							wrapMode: Text.WrapAtWordBoundaryOrAnywhere
							color: Theme.subtext0
							font.family: Theme.fontSans
							font.pixelSize: 12
						}
					}
				}
			}
			Command { text: "findmnt -b -o TARGET,SIZE,USED,AVAIL   ·   cat /proc/swaps" }
		}

		// ---- btrfs ----
		Column {
			visible: !!st.fs
			width: parent.width
			spacing: 10

			readonly property var u: st.fs && st.fs.usage ? st.fs.usage : null
			readonly property var o: st.fs ? st.fs.options : ({})

			Caption { text: "btrfs  " + (st.fs ? st.fs.target + "  " + st.fs.source : "") }

			// The device, split into what each chunk type has allocated (its
			// size x copies on disk) and what's still unallocated. The lighter
			// part of each block is allocated but not yet used.
			Row {
				id: alloc
				visible: !!parent.u
				readonly property var u: parent.u
				readonly property var blocks: {
					if (!u)
						return [];
					const colours = { Data: Theme.mauve, Metadata: Theme.peach, System: Theme.yellow };
					const out = u.profiles.map(p => ({
						name: p.type, disk: p.size * st.copies(p.profile), size: p.size, used: p.used,
						profile: p.profile, colour: colours[p.type] || Theme.subtext0
					}));
					out.push({ name: "Unallocated", disk: u.unallocated, size: u.unallocated, used: 0, profile: "", colour: Theme.surface0 });
					return out;
				}
				width: parent.width
				height: 22
				spacing: 2
				Repeater {
					model: alloc.blocks
					delegate: Rectangle {
						required property var modelData
						width: Math.max(3, (alloc.width - 2 * (alloc.blocks.length - 1)) * modelData.disk / alloc.u.device)
						height: alloc.height
						radius: 4
						color: modelData.name === "Unallocated" ? modelData.colour
							: Qt.rgba(modelData.colour.r, modelData.colour.g, modelData.colour.b, 0.35)
						Rectangle {
							width: parent.modelData.size > 0 ? parent.width * parent.modelData.used / parent.modelData.size : 0
							height: parent.height
							radius: 4
							color: parent.modelData.colour
						}
					}
				}
			}

			// Legend + numbers.
			Flow {
				visible: alloc.visible
				width: parent.width
				spacing: 18
				Repeater {
					model: alloc.blocks
					delegate: Row {
						required property var modelData
						spacing: 6
						Rectangle {
							width: 10
							height: 10
							radius: 2
							anchors.verticalCenter: parent.verticalCenter
							color: modelData.colour
						}
						Text {
							text: modelData.name === "Unallocated" ? "Unallocated " + st.size(modelData.size)
								: modelData.name + " " + st.size(modelData.used) + " / " + st.size(modelData.size)
									+ (st.copies(modelData.profile) > 1 ? "  (" + modelData.profile + ", ×" + st.copies(modelData.profile) + " on disk)" : "")
							color: Theme.subtext0
							font.family: Theme.fontSans
							font.pixelSize: 12
						}
					}
				}
			}

			// Key facts, as a two-column list.
			Grid {
				columns: 2
				columnSpacing: 18
				rowSpacing: 6
				topPadding: 4
				readonly property var o: parent.o
				readonly property var u: parent.u
				readonly property var facts: !st.fs ? [] : [
					["mounted as", o.topLevel ? "the top level (subvolid=5), no subvolumes: rolling back needs a move into subvolumes first"
						: "subvolume " + o.subvol + " (subvolid=" + o.subvolid + ")", o.topLevel ? Theme.yellow : Theme.text],
					["compression", o.compress || "off", Theme.text],
					["discard", o.discard ? o.discard + (o.discard === "async" ? ": trims as it goes, no fstrim job needed" : "") : "off (run fstrim now and then)", Theme.text],
					["free (est.)", u ? st.size(u.free) + "  ·  device " + st.size(u.device) + ", allocated " + st.size(u.allocated) : "—", Theme.text],
					["device errors", !st.fs.errors ? "not readable"
						: Object.entries(st.fs.errors).map(([k, v]) => v + " " + k.replace("_errs", "")).join(" · "),
						st.errorCount > 0 ? Theme.red : Theme.text]
				]
				Repeater {
					model: parent.facts.length * 2
					delegate: Text {
						required property int index
						readonly property var r: parent.facts[Math.floor(index / 2)]
						text: index % 2 === 0 ? r[0] : r[1]
						color: index % 2 === 0 ? Theme.overlay0 : r[2]
						font.family: Theme.fontSans
						font.pixelSize: 13
						width: index % 2 === 0 ? 110 : page.width - 128
						wrapMode: Text.WrapAtWordBoundaryOrAnywhere
					}
				}
			}

			Command { text: st.fs ? st.fs.command + "   ·   /sys/fs/btrfs/" + st.fs.uuid + "/devinfo/*/error_stats" : "" }
			Calm {
				text: "Needs root, so not shown: per-device chunks, subvolumes and scrub status (sudo btrfs filesystem usage / · sudo btrfs subvolume list / · sudo btrfs scrub status /)."
			}
		}

		// ---- biggest folders ----
		Column {
			width: parent.width
			spacing: 10

			readonly property var topDirs: (st.du.entries || []).slice(0, 12)
			readonly property var restDirs: (st.du.entries || []).slice(12)
			readonly property real biggest: topDirs.length ? topDirs[0].bytes : 1

			Caption { text: "Biggest folders in ~" }

			Row {
				spacing: 10
				MochaButton {
					text: duScan.running ? "Scanning…" : (st.du.time ? "Scan again" : "Scan")
					enabled: !duScan.running
					onClicked: duScan.running = true
				}
				MochaButton {
					text: "Open ncdu"
					onClicked: Quickshell.execDetached(["foot", "--working-directory=" + st.home,
						Topics.root + "/river/term.sh", "ncdu", "-x", st.home])
				}
			}
			Text {
				width: parent.width
				wrapMode: Text.WrapAtWordBoundaryOrAnywhere
				text: duScan.running ? "du is walking ~ (about 10 s)…"
					: st.du.error ? st.du.error
					: st.du.time ? "scanned " + st.when(st.du.time) + " in " + st.du.seconds + " s  ·  " + st.size(st.du.total) + " in ~"
						+ (st.du.unreadable ? "  ·  " + st.du.unreadable + " unreadable" : "")
					: "not scanned yet"
				color: st.du.error ? Theme.red : Theme.subtext0
				font.family: Theme.fontSans
				font.pixelSize: 13
			}

			Repeater {
				model: parent.topDirs
				delegate: Row {
					id: drow
					required property var modelData
					width: parent.width
					spacing: 14
					opacity: duScan.running ? 0.5 : 1
					Text {
						width: 80
						horizontalAlignment: Text.AlignRight
						text: st.size(drow.modelData.bytes)
						color: Theme.text
						font.family: Theme.fontSans
						font.pixelSize: 13
					}
					Bar {
						width: 140
						anchors.verticalCenter: parent.verticalCenter
						fraction: drow.modelData.bytes / drow.parent.biggest
						fill: Theme.blue
					}
					PathLink {
						width: parent.width - 80 - 140 - 28
						text: st.shortHome(drow.modelData.path)
						target: drow.modelData.path
					}
				}
			}
			Calm {
				visible: parent.topDirs.length > 0
				text: (parent.restDirs.length ? parent.restDirs.length + " smaller folders: " + st.size(parent.restDirs.reduce((a, e) => a + e.bytes, 0)) + "  ·  " : "")
					+ "files directly in ~: " + st.size(st.du.files)
			}
			Command {
				text: "du -x -d1 -B1 ~   (disk usage, root filesystem only; cached in ~/.cache/control-centre/storage-du.json)\n"
					+ "Open ncdu = foot ncdu -x ~"
			}
		}
	}

	// Scroll position marker, only when there's something to scroll.
	Rectangle {
		visible: st.contentHeight > st.height
		x: st.width - 6
		y: st.contentY + st.height * st.visibleArea.yPosition
		width: 4
		height: Math.max(30, st.height * st.visibleArea.heightRatio)
		radius: 2
		color: Theme.surface1
	}
}
