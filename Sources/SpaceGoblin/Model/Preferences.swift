import CoreGraphics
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

/// What box sizes on the map stand for.
enum SizeBy: String, CaseIterable, Identifiable {
    /// Space on disk.
    case space
    /// Number of files.
    case items
    var id: String { rawValue }
    var title: String {
        switch self {
        case .space: "Disk Space"
        case .items: "Number of Files"
        }
    }
}

/// How online-only files and folders (in the cloud, not downloaded) are drawn.
enum OnlineOnlyLook: String, CaseIterable, Identifiable {
    /// Diagonal stripes across the box.
    case hatched
    /// A dotted outline around a slightly faded box.
    case dotted
    var id: String { rawValue }
    var title: String {
        switch self {
        case .hatched: "Hatched"
        case .dotted: "Dotted outline"
        }
    }
}

/// What a scan leaves off its map (the Hide menu). Each scan has its own; new scans start with
/// the defaults in Settings → Hide.
struct HideRules: Codable, Equatable {
    var freeSpace = false
    var unaccounted = false
    /// Live disk scans: leave out the "Still scanning" block so what's been read fills the map.
    var unscanned = false
    var hidden = false

    var count: Int { [freeSpace, unaccounted, unscanned, hidden].filter { $0 }.count }
}

/// What the panel beside the map lists.
enum ListMode: String, CaseIterable, Identifiable {
    case items
    case duplicates
    var id: String { rawValue }
    var title: String {
        switch self {
        case .items: "Items"
        case .duplicates: "Possible Duplicates"
        }
    }
}

/// The map's spacing (Settings → Map Appearance → Spacing).
enum SpacingPreset: String, CaseIterable, Identifiable {
    /// Room around and inside every box (the original look).
    case cozy
    /// Boxes packed tight, with a hairline between the top-level folders.
    case compact
    var id: String { rawValue }
    var title: String {
        switch self {
        case .cozy: "Cozy"
        case .compact: "Compact"
        }
    }

    func apply(to s: inout TreemapStyle) {
        switch self {
        case .cozy:
            s.cornerRadius = TreemapStyle.defaultCornerRadius
            s.boxGap = TreemapStyle.defaultBoxGap
            s.topLevelGap = nil
            s.nestedPadding = TreemapStyle.defaultNestedPadding
            s.fileGap = TreemapStyle.defaultFileGap
        case .compact:
            s.cornerRadius = 4
            s.boxGap = 0
            s.topLevelGap = 0.25  // 0.5 pt between top-level folders
            s.nestedPadding = 2
            s.fileGap = 0.5
        }
    }
}

/// How fast zooming and hiding animate.
enum AnimationSpeed: String, CaseIterable, Identifiable {
    case off, slow, normal, fast
    var id: String { rawValue }
    var title: String {
        switch self {
        case .off: "Off"
        case .slow: "Slow"
        case .normal: "Normal"
        case .fast: "Fast"
        }
    }
    /// Multiplies the animations' lengths.
    var factor: Double {
        switch self {
        case .off: 0
        case .slow: 2
        case .normal: 1
        case .fast: 0.55
        }
    }
}

/// How the map is drawn: corner rounding, spacing, text. Passed to layout and rendering.
struct TreemapStyle: Equatable {
    static let defaultCornerRadius: Double = 4
    static let defaultBoxGap: Double = 1
    static let defaultNestedPadding: Double = 3
    static let defaultFileGap: Double = 1
    static let defaultTextScale: Double = 1

    /// Folder corner radius in points; other shapes follow it.
    var cornerRadius: CGFloat = defaultCornerRadius
    /// Space around each folder box (so twice this between neighboring folders).
    var boxGap: CGFloat = defaultBoxGap
    /// If set, the space around each top-level box instead of `boxGap`.
    var topLevelGap: CGFloat?
    /// Space between a folder's edge and the boxes inside it.
    var nestedPadding: CGFloat = defaultNestedPadding
    /// Space around each file (so twice this between neighboring files).
    var fileGap: CGFloat = defaultFileGap
    /// Text size, relative to the standard 11 pt.
    var textScale: CGFloat = defaultTextScale
    /// File names and sizes, and the labels on small-items, free-space and similar blocks.
    var showFileNames = true
    /// Folders this many levels below the current view and deeper get no name strip.
    /// 0 = all levels, -1 = none (folders get no name strip at all, leaving more room).
    var folderNameDepth = 0
    /// A folder that holds nothing but one other folder (and so on) is drawn as one box, "a/b/c".
    var combineChains = false
    /// Packages (.app, .photoslibrary…) are drawn as single files instead of folders with
    /// their contents inside. They can still be zoomed into from the menu or with Return.
    var packagesAsFiles = false
    var sizeBy: SizeBy = .space
    /// Online-only files count at their full size (see `FilterOptions.fullSizeOnlineOnly`).
    var fullSizeOnlineOnly = false
    var onlineLook: OnlineOnlyLook = .hatched
    var fileTypes: FileTypes = .standard

    /// Height of a folder's name strip.
    var headerHeight: CGFloat { (17 * textScale).rounded() }

    /// Whether a folder at `depth` (0 = top level of the view) shows its name.
    func showsFolderName(depth: Int) -> Bool {
        folderNameDepth == 0 || (folderNameDepth > 0 && depth < folderNameDepth)
    }

    /// With folder names shown only a few levels deep, the first level without names gets a
    /// "…" strip instead, so it's clear there's more inside.
    func showsEllipsis(depth: Int) -> Bool {
        folderNameDepth > 0 && depth == folderNameDepth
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
    /// What the panel beside the map lists: the current folder's items or possible duplicates.
    var listMode: ListMode { didSet { defaults.set(listMode.rawValue, forKey: "listMode") } }
    var animationSpeed: AnimationSpeed { didSet { defaults.set(animationSpeed.rawValue, forKey: "animationSpeed") } }
    // Hide defaults for new scans (Settings → Hide). Each scan keeps its own copy (`hideByScan`),
    // changed from the Hide menu, so changing these doesn't touch scans already open or saved.
    // (Before 2.17 these applied to every scan; the keys are the same.)
    var hideHidden: Bool { didSet { defaults.set(hideHidden, forKey: "hideHidden") } }
    var hideFreeSpace: Bool { didSet { defaults.set(hideFreeSpace, forKey: "hideFreeSpace") } }
    var hideUnaccounted: Bool { didSet { defaults.set(hideUnaccounted, forKey: "hideUnaccounted") } }
    var hideUnscanned: Bool { didSet { defaults.set(hideUnscanned, forKey: "hideUnscanned") } }
    /// Each scan's hide rules: scanned location → rules.
    var hideByScan: [String: HideRules] {
        didSet { defaults.set(try? JSONEncoder().encode(hideByScan), forKey: "hideByScan") }
    }
    /// Items hidden with Hide, per scan: scanned location → hidden paths in it.
    var hiddenByScan: [String: [String]] { didSet { defaults.set(hiddenByScan, forKey: "hiddenByScan") } }

    // Map appearance (see `TreemapStyle`).
    var spacing: SpacingPreset { didSet { defaults.set(spacing.rawValue, forKey: "spacing") } }
    var textScale: Double { didSet { defaults.set(textScale, forKey: "textScale") } }
    var showFileNames: Bool { didSet { defaults.set(showFileNames, forKey: "showFileNames") } }
    var folderNameDepth: Int { didSet { defaults.set(folderNameDepth, forKey: "folderNameDepth") } }
    var combineChains: Bool { didSet { defaults.set(combineChains, forKey: "combineChains") } }
    var packagesAsFiles: Bool { didSet { defaults.set(packagesAsFiles, forKey: "packagesAsFiles") } }
    var sizeBy: SizeBy { didSet { defaults.set(sizeBy.rawValue, forKey: "sizeBy") } }
    /// Online-only files (cloud files that aren't downloaded) count at their full size instead
    /// of the space they take on disk (none).
    var fullSizeOnlineOnly: Bool { didSet { defaults.set(fullSizeOnlineOnly, forKey: "fullSizeOnlineOnly") } }
    var onlineLook: OnlineOnlyLook { didSet { defaults.set(onlineLook.rawValue, forKey: "onlineLook") } }
    /// File-type categories for Color By File Type (Settings → File Types).
    var fileTypes: FileTypes {
        didSet { defaults.set(try? JSONEncoder().encode(fileTypes), forKey: "fileTypes") }
    }
    /// Width of the Home screen's sidebar (New Scan and Recent Scans).
    var homeSidebarWidth: Double { didSet { defaults.set(homeSidebarWidth, forKey: "homeSidebarWidth") } }
    /// Width of the list beside the map.
    var listWidth: Double { didSet { defaults.set(listWidth, forKey: "listWidth") } }

    private init() {
        let d = UserDefaults.standard
        d.register(defaults: [
            "animateZoom": true,
            "textScale": TreemapStyle.defaultTextScale,
            "showFileNames": true,
            "listWidth": 300.0,
            "homeSidebarWidth": 340.0,
        ])
        colorMode = ColorMode(rawValue: d.string(forKey: "colorMode") ?? "") ?? .folder
        scanDisplay = ScanDisplay(rawValue: d.string(forKey: "scanDisplay") ?? "") ?? .liveMap
        liveUpdates = LiveUpdates(rawValue: d.string(forKey: "liveUpdates") ?? "") ?? .fast
        showList = d.bool(forKey: "showList")
        listMode = ListMode(rawValue: d.string(forKey: "listMode") ?? "") ?? .items
        d.removeObject(forKey: "showHoverInfo")  // removed in 2.15: hover info is always on
        // Before 2.21 animation was just on or off.
        animationSpeed = AnimationSpeed(rawValue: d.string(forKey: "animationSpeed") ?? "")
            ?? (d.object(forKey: "animateZoom") != nil && !d.bool(forKey: "animateZoom") ? .off : .normal)
        d.removeObject(forKey: "animateZoom")
        hideHidden = d.bool(forKey: "hideHidden")
        d.removeObject(forKey: "hideRestricted")  // removed in 2.23 with the Restricted Files rule
        hideFreeSpace = d.bool(forKey: "hideFreeSpace")
        hideUnaccounted = d.bool(forKey: "hideUnaccounted")
        hideUnscanned = d.bool(forKey: "hideUnscanned")
        var byScan = d.dictionary(forKey: "hiddenByScan") as? [String: [String]] ?? [:]
        // Before 2.15 hidden items applied to every scan. Give each one to the recent scans it's in.
        if let old = d.stringArray(forKey: "ignoredPaths") {
            for scan in RecentsStore.shared.items.map(\.path) {
                let inScan = old.filter { Self.path($0, isInside: scan) }
                if !inScan.isEmpty { byScan[scan, default: []].append(contentsOf: inScan.filter { !(byScan[scan] ?? []).contains($0) }) }
            }
            d.set(byScan, forKey: "hiddenByScan")
            d.removeObject(forKey: "ignoredPaths")
        }
        hiddenByScan = byScan
        hideByScan = d.data(forKey: "hideByScan").flatMap { try? JSONDecoder().decode([String: HideRules].self, from: $0) } ?? [:]
        // Before 2.21 spacing was set with sliders; those settings give way to the presets.
        spacing = SpacingPreset(rawValue: d.string(forKey: "spacing") ?? "") ?? .cozy
        for k in ["cornerRadius", "boxGap", "nestedPadding", "fileGap"] { d.removeObject(forKey: k) }
        textScale = d.double(forKey: "textScale")
        // Before 2.13 one Show Text setting covered both; carry it over once.
        if d.object(forKey: "showText") != nil {
            if !d.bool(forKey: "showText") {
                d.set(false, forKey: "showFileNames")
                d.set(-1, forKey: "folderNameDepth")
            }
            d.removeObject(forKey: "showText")
        }
        showFileNames = d.bool(forKey: "showFileNames")
        folderNameDepth = d.integer(forKey: "folderNameDepth")
        combineChains = d.bool(forKey: "combineChains")
        packagesAsFiles = d.bool(forKey: "packagesAsFiles")
        listWidth = d.double(forKey: "listWidth")
        sizeBy = SizeBy(rawValue: d.string(forKey: "sizeBy") ?? "") ?? .space
        fullSizeOnlineOnly = d.bool(forKey: "fullSizeOnlineOnly")
        onlineLook = OnlineOnlyLook(rawValue: d.string(forKey: "onlineLook") ?? "") ?? .hatched
        fileTypes = d.data(forKey: "fileTypes").flatMap { try? JSONDecoder().decode(FileTypes.self, from: $0) } ?? .standard
        homeSidebarWidth = d.double(forKey: "homeSidebarWidth")
    }

    var style: TreemapStyle {
        var s = TreemapStyle(textScale: textScale, showFileNames: showFileNames, folderNameDepth: folderNameDepth,
                             combineChains: combineChains, packagesAsFiles: packagesAsFiles, sizeBy: sizeBy,
                             fullSizeOnlineOnly: fullSizeOnlineOnly, onlineLook: onlineLook, fileTypes: fileTypes)
        spacing.apply(to: &s)
        return s
    }

    /// Puts rounding, spacing and text back the way they come.
    func resetAppearance() {
        spacing = .cozy
        textScale = TreemapStyle.defaultTextScale
        showFileNames = true
        folderNameDepth = 0
        combineChains = false
        packagesAsFiles = false
    }

    /// The hide settings for the scan of `scan`: its own rules and hidden items.
    func filter(for scan: String) -> FilterOptions {
        let h = hideRules(in: scan)
        return FilterOptions(hideHidden: h.hidden, hideFreeSpace: h.freeSpace, hideUnaccounted: h.unaccounted,
                             fullSizeOnlineOnly: fullSizeOnlineOnly, ignoredPaths: Set(hiddenPaths(in: scan)))
    }

    /// The defaults new scans start with (Settings → Hide).
    var defaultHideRules: HideRules {
        HideRules(freeSpace: hideFreeSpace, unaccounted: hideUnaccounted, unscanned: hideUnscanned,
                  hidden: hideHidden)
    }

    /// The hide rules of the scan of `scan` (the defaults until it has its own).
    func hideRules(in scan: String) -> HideRules { hideByScan[scan] ?? defaultHideRules }

    func setHideRules(_ rules: HideRules, in scan: String) { hideByScan[scan] = rules }

    /// Gives a scan its own copy of the current defaults, if it doesn't have rules yet, so later
    /// changes to the defaults leave it alone. Called when a scan starts or is restored.
    func adoptHideRules(for scan: String) {
        if hideByScan[scan] == nil { hideByScan[scan] = defaultHideRules }
    }

    /// Items hidden in the scan of `scan`.
    func hiddenPaths(in scan: String) -> [String] { hiddenByScan[scan] ?? [] }

    func ignore(_ path: String, in scan: String) {
        guard !hiddenPaths(in: scan).contains(path) else { return }
        hiddenByScan[scan, default: []].append(path)
    }

    func unignore(_ path: String, in scan: String) {
        var list = hiddenPaths(in: scan)
        list.removeAll { $0 == path }
        hiddenByScan[scan] = list.isEmpty ? nil : list
    }

    /// Unhides everything in one scan.
    func clearIgnored(in scan: String) {
        hiddenByScan[scan] = nil
    }

    /// Forgets a closed scan's hidden items and hide rules.
    func forgetScan(_ scan: String) {
        hiddenByScan[scan] = nil
        hideByScan[scan] = nil
    }

    static func path(_ p: String, isInside scan: String) -> Bool {
        p == scan || p.hasPrefix(scan == "/" ? "/" : scan + "/")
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
