import Foundation
import Observation

enum ColorMode: String, CaseIterable, Identifiable {
    case folder
    case fileType
    var id: String { rawValue }
    var title: String {
        switch self {
        case .folder: "Folder"
        case .fileType: "File Type"
        }
    }
}

/// What a window shows while its scan runs.
enum ScanDisplay: String, CaseIterable, Identifiable {
    /// The treemap, built from what's been read so far (look-only until the scan finishes).
    case liveMap
    /// A progress screen with stats.
    case progress
    var id: String { rawValue }
    var title: String {
        switch self {
        case .liveMap: "Live Map"
        case .progress: "Progress"
        }
    }
}

/// How often the live map redraws during a scan.
enum LiveUpdates: String, CaseIterable, Identifiable {
    /// Several times a second, as new folders come in.
    case fast
    /// About once a second.
    case calm
    var id: String { rawValue }
    var title: String {
        switch self {
        case .fast: "Fast"
        case .calm: "Calm"
        }
    }
    var interval: TimeInterval {
        switch self {
        case .fast: 0.2
        case .calm: 0.75
        }
    }
}

/// App-wide settings, persisted in UserDefaults and shared by all windows.
@Observable @MainActor
final class Preferences {
    static let shared = Preferences()

    @ObservationIgnored private let defaults = UserDefaults.standard

    var colorMode: ColorMode { didSet { defaults.set(colorMode.rawValue, forKey: "colorMode") } }
    var scanDisplay: ScanDisplay { didSet { defaults.set(scanDisplay.rawValue, forKey: "scanDisplay") } }
    var liveUpdates: LiveUpdates { didSet { defaults.set(liveUpdates.rawValue, forKey: "liveUpdates") } }
    /// The list of the current folder's items, beside the map.
    var showList: Bool { didSet { defaults.set(showList, forKey: "showList") } }
    var showHoverInfo: Bool { didSet { defaults.set(showHoverInfo, forKey: "showHoverInfo") } }
    var animateZoom: Bool { didSet { defaults.set(animateZoom, forKey: "animateZoom") } }
    var hideHidden: Bool { didSet { defaults.set(hideHidden, forKey: "hideHidden") } }
    var hideRestricted: Bool { didSet { defaults.set(hideRestricted, forKey: "hideRestricted") } }
    var hideFreeSpace: Bool { didSet { defaults.set(hideFreeSpace, forKey: "hideFreeSpace") } }
    var hideUnaccounted: Bool { didSet { defaults.set(hideUnaccounted, forKey: "hideUnaccounted") } }
    /// Live disk scans: leave out the "Still scanning" block so what's been read fills the map.
    var hideUnscanned: Bool { didSet { defaults.set(hideUnscanned, forKey: "hideUnscanned") } }
    var ignoredPaths: [String] { didSet { defaults.set(ignoredPaths, forKey: "ignoredPaths") } }

    private init() {
        let d = UserDefaults.standard
        d.register(defaults: [
            "showHoverInfo": true,
            "animateZoom": true,
        ])
        colorMode = ColorMode(rawValue: d.string(forKey: "colorMode") ?? "") ?? .folder
        scanDisplay = ScanDisplay(rawValue: d.string(forKey: "scanDisplay") ?? "") ?? .liveMap
        liveUpdates = LiveUpdates(rawValue: d.string(forKey: "liveUpdates") ?? "") ?? .fast
        showList = d.bool(forKey: "showList")
        showHoverInfo = d.bool(forKey: "showHoverInfo")
        animateZoom = d.bool(forKey: "animateZoom")
        hideHidden = d.bool(forKey: "hideHidden")
        hideRestricted = d.bool(forKey: "hideRestricted")
        hideFreeSpace = d.bool(forKey: "hideFreeSpace")
        hideUnaccounted = d.bool(forKey: "hideUnaccounted")
        hideUnscanned = d.bool(forKey: "hideUnscanned")
        ignoredPaths = d.stringArray(forKey: "ignoredPaths") ?? []
    }

    var filter: FilterOptions {
        FilterOptions(hideHidden: hideHidden, hideRestricted: hideRestricted,
                      hideFreeSpace: hideFreeSpace, hideUnaccounted: hideUnaccounted, ignoredPaths: Set(ignoredPaths))
    }

    func ignore(_ path: String) {
        guard !ignoredPaths.contains(path) else { return }
        ignoredPaths.append(path)
    }

    func unignore(_ path: String) {
        ignoredPaths.removeAll { $0 == path }
    }

    func clearIgnored() {
        ignoredPaths.removeAll()
    }
}

// MARK: - Recents

struct RecentScan: Codable, Identifiable, Hashable {
    var path: String
    var date: Date
    var size: Int64
    var fileCount: Int
    var id: String { path }
}

@Observable @MainActor
final class RecentsStore {
    static let shared = RecentsStore()
    private static let key = "recentScans"

    private(set) var items: [RecentScan] = []

    private init() {
        if let data = UserDefaults.standard.data(forKey: Self.key),
           let decoded = try? JSONDecoder().decode([RecentScan].self, from: data) {
            items = decoded
        }
    }

    func record(path: String, size: Int64, fileCount: Int, date: Date = Date()) {
        items.removeAll { $0.path == path }
        items.insert(RecentScan(path: path, date: date, size: size, fileCount: fileCount), at: 0)
        if items.count > 25 { items.removeLast(items.count - 25) }
        save()
    }

    func remove(_ path: String) {
        items.removeAll { $0.path == path }
        save()
    }

    func clear() {
        items.removeAll()
        save()
    }

    private func save() {
        if let data = try? JSONEncoder().encode(items) {
            UserDefaults.standard.set(data, forKey: Self.key)
        }
    }
}
