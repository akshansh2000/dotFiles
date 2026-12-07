// icloud-state DIR [--list]: how much of DIR (in iCloud Drive) is uploaded and
// how much is cloud-only, as JSON. Reads macOS's own flags, changes nothing.
// Part of the laptop backup (~/.config/backup/mac, see README.md there).
// Build on the Mac: swiftc -O -o ~/.local/bin/icloud-state icloud-state.swift
import Foundation

let args = CommandLine.arguments.dropFirst()
guard let dir = args.first(where: { !$0.hasPrefix("--") }) else {
    FileHandle.standardError.write("usage: icloud-state DIR [--list]\n".data(using: .utf8)!)
    exit(2)
}
let list = args.contains("--list")
let keys: [URLResourceKey] = [.isRegularFileKey, .isUbiquitousItemKey, .ubiquitousItemIsUploadedKey,
                              .ubiquitousItemDownloadingStatusKey, .fileSizeKey]
let root = URL(fileURLWithPath: dir)
var files = 0, uploaded = 0, pending = 0, pendingBytes = 0, dataless = 0, datalessBytes = 0
var items: [[String: Any]] = []

if let e = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys) {
    for case let u as URL in e {
        guard let v = try? u.resourceValues(forKeys: Set(keys)), v.isRegularFile == true else { continue }
        let size = v.fileSize ?? 0
        let up = v.ubiquitousItemIsUploaded ?? false
        let cloudOnly = v.ubiquitousItemDownloadingStatus == .notDownloaded
        files += 1
        if up { uploaded += 1 } else { pending += 1; pendingBytes += size }
        if cloudOnly { dataless += 1; datalessBytes += size }
        if list {
            let rel = String(u.path.dropFirst(root.path.count + 1))
            items.append(["path": rel, "size": size, "uploaded": up, "dataless": cloudOnly])
        }
    }
}
var out: [String: Any] = ["files": files, "uploaded": uploaded, "pending": pending,
                          "pending_bytes": pendingBytes, "dataless": dataless, "dataless_bytes": datalessBytes]
if list { out["items"] = items }
let data = try! JSONSerialization.data(withJSONObject: out, options: [.sortedKeys])
print(String(data: data, encoding: .utf8)!)
