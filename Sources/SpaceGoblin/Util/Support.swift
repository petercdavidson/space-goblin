import AppKit
import Foundation
import SwiftUI

enum Fmt {
    nonisolated(unsafe) private static let byteFormatter: ByteCountFormatter = {
        let f = ByteCountFormatter()
        f.countStyle = .file
        f.allowsNonnumericFormatting = false
        return f
    }()

    private static let numberFormatter: NumberFormatter = {
        let f = NumberFormatter()
        f.numberStyle = .decimal
        return f
    }()

    private static let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .medium
        f.timeStyle = .short
        return f
    }()

    private static let shortDateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .medium
        f.timeStyle = .none
        f.doesRelativeDateFormatting = true
        return f
    }()

    private static let relativeFormatter: RelativeDateTimeFormatter = {
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .full
        return f
    }()

    /// "2 minutes ago", or "just now" within the last 10 seconds.
    static func relative(_ d: Date) -> String {
        Date().timeIntervalSince(d) < 10 ? "just now" : relativeFormatter.localizedString(for: d, relativeTo: Date())
    }

    /// For "Scanned 3 days ago": orange once results are over a day old, red over a week.
    static func ageStyle(_ d: Date, otherwise: some ShapeStyle) -> AnyShapeStyle {
        let age = Date().timeIntervalSince(d)
        if age > 7 * 24 * 60 * 60 { return AnyShapeStyle(Color.red) }
        if age > 24 * 60 * 60 { return AnyShapeStyle(Color.orange) }
        return AnyShapeStyle(otherwise)
    }

    static func size(_ bytes: Int64) -> String { byteFormatter.string(fromByteCount: bytes) }
    static func count(_ n: Int) -> String { numberFormatter.string(from: NSNumber(value: n)) ?? "\(n)" }
    static func files(_ n: Int) -> String { count(n) + (n == 1 ? " file" : " files") }
    /// What an item amounts to on the map: its size, or with Size By: Number of Files, its file
    /// count. `used` leaves out a disk's free space (`FileNode.usedDisplaySize`).
    @MainActor static func amount(_ node: FileNode, used: Bool = false) -> String {
        Preferences.shared.sizeBy == .items ? files(node.displayCount) : size(used ? node.usedDisplaySize : node.displaySize)
    }
    static func date(_ d: Date) -> String { dateFormatter.string(from: d) }
    static func shortDate(_ d: Date) -> String { shortDateFormatter.string(from: d) }
    static func abbreviate(_ path: String) -> String { (path as NSString).abbreviatingWithTildeInPath }
    /// What to call an item in hover text and toasts: its path, except a disk, whose path can be
    /// just "/" (the startup disk), goes by its name.
    @MainActor static func place(_ node: FileNode) -> String {
        node.isRoot && node.path == "/" ? "\(node.displayName) (/)" : abbreviate(node.path)
    }

    static func duration(_ t: TimeInterval) -> String {
        if t < 60 { return String(format: "%.1fs", t) }
        return "\(Int(t) / 60)m \(Int(t) % 60)s"
    }

    static func percent(_ part: Int64, of whole: Int64) -> String {
        guard whole > 0 else { return "" }
        let p = Double(part) / Double(whole) * 100
        if p < 0.1 { return "<0.1%" }
        return String(format: p < 10 ? "%.1f%%" : "%.0f%%", p)
    }
}

enum Icons {
    nonisolated(unsafe) private static let cache = NSCache<NSString, NSImage>()

    static func icon(forPath path: String) -> NSImage {
        if let img = cache.object(forKey: path as NSString) { return img }
        let img = NSWorkspace.shared.icon(forFile: path)
        cache.setObject(img, forKey: path as NSString)
        return img
    }
}

enum Permissions {
    /// The system TCC database is only readable by processes with Full Disk Access.
    static func hasFullDiskAccess() -> Bool {
        let fd = open("/Library/Application Support/com.apple.TCC/TCC.db", O_RDONLY)
        if fd >= 0 {
            close(fd)
            return true
        }
        return false
    }

    static func openFullDiskAccessSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") {
            NSWorkspace.shared.open(url)
        }
    }
}

struct VolumeInfo: Identifiable, Hashable {
    let path: String
    let name: String
    let total: Int64
    let free: Int64
    let isRemovable: Bool
    var id: String { path }
    var used: Int64 { max(0, total - free) }
    var fractionUsed: Double { total > 0 ? Double(used) / Double(total) : 0 }

    /// Free space for a volume. `volumeAvailableCapacityForImportantUsage` includes purgeable space on
    /// APFS, but reports 0 (not nil) on SMB, HFS+, exFAT and other volumes, so take the larger value.
    static func freeSpace(_ v: URLResourceValues) -> Int64 {
        max(v.volumeAvailableCapacityForImportantUsage ?? 0, Int64(v.volumeAvailableCapacity ?? 0))
    }

    static func mounted() -> [VolumeInfo] {
        let keys: [URLResourceKey] = [
            .volumeLocalizedNameKey, .volumeTotalCapacityKey, .volumeAvailableCapacityForImportantUsageKey,
            .volumeAvailableCapacityKey, .volumeIsBrowsableKey, .volumeIsRemovableKey, .volumeIsEjectableKey,
        ]
        guard let urls = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: keys, options: [.skipHiddenVolumes]) else {
            return []
        }
        return urls.compactMap { url in
            guard let v = try? url.resourceValues(forKeys: Set(keys)),
                  v.volumeIsBrowsable ?? true,
                  let total = v.volumeTotalCapacity, total > 0 else { return nil }
            let free = VolumeInfo.freeSpace(v)
            return VolumeInfo(path: url.path, name: v.volumeLocalizedName ?? url.lastPathComponent,
                              total: Int64(total), free: free,
                              isRemovable: (v.volumeIsRemovable ?? false) || (v.volumeIsEjectable ?? false))
        }
    }
}

struct Location: Identifiable, Hashable {
    let name: String
    let path: String
    var id: String { path }

    static func standard() -> [Location] {
        let home = NSHomeDirectory()
        let fm = FileManager.default
        var list: [Location] = [
            Location(name: NSUserName(), path: home),
            Location(name: "Applications", path: "/Applications"),
            Location(name: "Desktop", path: home + "/Desktop"),
            Location(name: "Documents", path: home + "/Documents"),
            Location(name: "Downloads", path: home + "/Downloads"),
            Location(name: "Library", path: home + "/Library"),
            Location(name: "Movies", path: home + "/Movies"),
            Location(name: "Music", path: home + "/Music"),
            Location(name: "Pictures", path: home + "/Pictures"),
            Location(name: "Public", path: home + "/Public"),
            Location(name: "iCloud Drive", path: home + "/Library/Mobile Documents/com~apple~CloudDocs"),
            Location(name: "Developer", path: home + "/Developer"),
            Location(name: "System Library", path: "/Library"),
            Location(name: "Users", path: "/Users"),
        ]
        list.removeAll { !fm.fileExists(atPath: $0.path) }
        return list
    }
}
