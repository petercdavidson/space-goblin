import Foundation
import Observation

/// One scanned location: a live scan while it runs, then its results, kept (and saved to disk,
/// see `ScanArchive`) for 24 hours, until the location is rescanned, or until the user closes
/// it. Shared by all windows.
///
/// While scanning, the tree grows on the main thread: every refresh takes the directory reads
/// the scanner's workers have finished, attaches them, and recomputes sizes for just the parts
/// that changed. A directory loses its `.scanning` flag once everything under it has been read.
/// The treemap is a best guess from what's been read so far: folders are drawn at their size so
/// far, so the layout shifts as the scan goes and ends up as the final one.
@Observable @MainActor
final class ScanSession: Identifiable {
    enum State { case scanning, done, failed, cancelled }

    /// How often the treemap is refreshed during a scan.
    static let refreshInterval: TimeInterval = 0.75

    let id = UUID()
    let path: String
    let root: FileNode
    let isVolume: Bool
    /// Volume scans: bytes in use on the volume, the target for the progress bar.
    let estimate: Int64?
    let start = Date()

    private(set) var state: State = .scanning
    private(set) var progress = ScanProgress()
    /// Bumped whenever the tree's sizes, order, or filtering change.
    private(set) var treeVersion = 0
    private(set) var result: ScanResult?

    var isScanning: Bool { state == .scanning }
    var displayName: String { root.displayName }

    /// 0…1 for volume scans, nil when there's nothing to compare against.
    var fractionDone: Double? {
        guard isScanning, let estimate, estimate > 0 else { return nil }
        return min(Double(progress.bytes) / Double(estimate), 0.99)
    }

    @ObservationIgnored var onFinish: ((ScanSession) -> Void)?
    /// Nil for results restored from disk.
    @ObservationIgnored private let scanner: Scanner?
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var lastRefresh = Date.distantPast
    @ObservationIgnored private var appliedFilter: FilterOptions
    /// Folders ignored mid-scan, so the scan stopped reading inside them.
    @ObservationIgnored private(set) var skipRoots: [FileNode] = []
    /// The folders under those that were left unread (each has the `.skipped` flag).
    @ObservationIgnored private var skippedNodes: [FileNode] = []

    private var prefs: Preferences { .shared }

    /// Returns nil if the path can't be read.
    init?(path: String) {
        let scanner = Scanner(path: path, filter: Preferences.shared.filter, live: true)
        guard let root = scanner.root else { return nil }
        self.scanner = scanner
        self.path = scanner.rootPath
        self.root = root
        self.isVolume = scanner.isVolume
        self.estimate = scanner.estimatedTotal
        self.appliedFilter = Preferences.shared.filter

        // A disk is drawn at its full size from the start: what's been read, free space, and
        // (drawn by the layout) a "still scanning" block for the rest that shrinks as the scan goes.
        if isVolume && root.kind == .directory, let fs = Scanner.freeSpaceNode(forVolume: self.path) {
            fs.parent = root
            root.children.append(fs)
        }
        root.markDirty()
        root.applyFilters(appliedFilter)
    }

    /// Finished results saved by an earlier run of the app.
    init(restoring a: ScanArchive.Loaded) {
        scanner = nil
        path = a.path
        root = a.root
        isVolume = a.isVolume
        estimate = nil
        appliedFilter = Preferences.shared.filter
        root.applyFilters(appliedFilter)
        result = ScanResult(root: root, rootPath: path, isVolume: isVolume,
                            fileCount: a.fileCount, dirCount: a.dirCount, unreadableCount: a.unreadableCount,
                            unreadable: a.unreadable, duration: a.duration, date: a.date, appliedFilter: appliedFilter)
        progress = ScanProgress(files: a.fileCount, dirs: a.dirCount, bytes: root.size)
        state = .done
        treeVersion = 1
    }

    /// Finished results older than `ScanArchive.lifetime`.
    var isExpired: Bool {
        guard let result else { return false }
        return Date().timeIntervalSince(result.date) >= ScanArchive.lifetime
    }

    /// Saves the results to disk (after the scan, and again when part of it is rescanned).
    func save() {
        if let result { ScanArchive.save(result) }
    }

    func begin() {
        guard let scanner else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        timer?.tolerance = 0.03
        Task { [weak self] in
            let r = await scanner.scan()
            self?.finish(r)
        }
    }

    func cancel() {
        guard isScanning else { return }
        scanner?.cancel()
        timer?.invalidate()
        timer = nil
        state = .cancelled
    }

    private func tick() {
        guard let scanner else { return }
        progress = scanner.snapshot
        // Refresh sooner the first time so something shows up right away.
        let interval = treeVersion < 2 ? 0.3 : Self.refreshInterval
        if Date().timeIntervalSince(lastRefresh) >= interval { refresh() }
    }

    /// Attaches the directory reads finished since the last refresh and recomputes sizes.
    private func refresh() {
        lastRefresh = Date()
        guard let (reads, _) = scanner?.takeReads() else { return }
        guard !reads.isEmpty else { return }
        let t0 = CFAbsoluteTimeGetCurrent()
        for r in reads { apply(r) }
        applyCurrentFilters()
        if ProcessInfo.processInfo.environment["SG_TRACE"] != nil {
            print(String(format: "refresh: %d reads in %.1fms", reads.count, (CFAbsoluteTimeGetCurrent() - t0) * 1000))
        }
    }

    /// Live scan: stops reading inside a folder that was just ignored. If it's un-ignored later,
    /// the window reads it again once the scan is done (see `WindowModel.rescanSkipped`).
    func skip(_ node: FileNode) {
        guard isScanning, node.isDirectory, node.flags.contains(.scanning) else { return }
        if !skipRoots.contains(where: { $0 === node }) { skipRoots.append(node) }
        scanner?.skip(node.path)
    }

    /// Live scan: a skipped folder was un-ignored, so read whatever of it hasn't been reached yet.
    func unskip(_ node: FileNode) {
        scanner?.unskip(node.path)
    }

    /// After the scan: stops tracking a skip root, and says whether anything under it was left
    /// unread (so it needs reading again).
    func finishSkip(_ node: FileNode) -> Bool {
        skipRoots.removeAll { $0 === node }
        let before = skippedNodes.count
        skippedNodes.removeAll { $0.isSelfOrDescendant(of: node) }
        return skippedNodes.count != before
    }

    private func apply(_ read: Scanner.DirectoryRead) {
        let dir = read.node
        if read.skipped {
            dir.flags.insert(.skipped)
            skippedNodes.append(dir)
        }
        if !read.ok { dir.flags.insert([.unreadable, .restricted]) }
        var subdirs: Int32 = 0
        for c in read.children where c.kind == .directory { subdirs += 1 }
        dir.children.append(contentsOf: read.children)
        dir.pendingSubdirs = subdirs
        dir.markDirty()
        if subdirs == 0 { complete(dir) }
    }

    /// Marks a fully read directory done, and any ancestors that were only waiting on it.
    private func complete(_ dir: FileNode) {
        var n = dir
        while true {
            n.flags.remove(.scanning)
            guard let p = n.parent else { return }
            p.pendingSubdirs -= 1
            if p.pendingSubdirs > 0 { return }
            n = p
        }
    }

    private func finish(_ r: ScanResult?) {
        timer?.invalidate()
        timer = nil
        guard state == .scanning else { return }  // cancelled
        guard let r else {
            state = .failed
            onFinish?(self)
            return
        }
        refresh()  // the workers are done, so this takes everything that's left
        root.flags.remove(.scanning)  // only matters for an empty folder
        root.applyFilters(prefs.filter, onlyDirty: true)  // bring root.size up to date
        if isVolume { addUnaccountedSpace() }
        root.markDirty()
        if let scanner { progress = scanner.snapshot }
        result = ScanResult(root: root, rootPath: path, isVolume: isVolume,
                            fileCount: r.fileCount, dirCount: r.dirCount, unreadableCount: r.unreadableCount,
                            unreadable: r.unreadable,
                            duration: r.duration, date: r.date, appliedFilter: appliedFilter)
        state = .done
        applyCurrentFilters()
        RecentsStore.shared.record(path: path, size: root.size, fileCount: root.fileCount, date: r.date)
        save()
        onFinish?(self)
    }

    /// After a disk scan: what the disk says is in use, minus what the scan counted, as an
    /// "Unreadable & system" block so the map adds up to the disk. Skipped when it's negligible
    /// (or negative, e.g. when cloned files were counted more than once).
    private func addUnaccountedSpace() {
        guard let v = try? URL(fileURLWithPath: path).resourceValues(forKeys: [.volumeTotalCapacityKey, .volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey]),
              let total = v.volumeTotalCapacity else { return }
        let used = Int64(total) - VolumeInfo.freeSpace(v)
        let missing = used - root.size
        guard missing > max(100_000_000, used / 1000) else { return }
        let n = FileNode(name: "Unreadable & System", kind: .unaccounted, size: missing)
        n.parent = root
        root.children.append(n)
    }

    /// Brings sizes and filtering up to date with the current ignore settings: a full pass if the
    /// settings changed since last time (or `full`), otherwise only what changed in the tree.
    func applyCurrentFilters(full: Bool = false) {
        let f = prefs.filter
        root.applyFilters(f, onlyDirty: !full && f == appliedFilter)
        appliedFilter = f
        treeVersion += 1
    }
}

/// All scan sessions in the app, most recent first.
@Observable @MainActor
final class ScanStore {
    static let shared = ScanStore()
    private(set) var sessions: [ScanSession] = []
    @ObservationIgnored private var expiryTimer: Timer?

    private init() {
        restoreSaved()
        expiryTimer = Timer.scheduledTimer(withTimeInterval: 10 * 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.closeExpired() }
        }
    }

    /// Brings back the results saved in the last 24 hours (decoded in the background).
    private func restoreSaved() {
        guard ScanArchive.enabled else { return }
        Task.detached(priority: .userInitiated) {
            let loaded = ScanArchive.loadAll()
            await MainActor.run {
                let store = ScanStore.shared
                for l in loaded where store.session(for: l.path) == nil {
                    store.sessions.append(ScanSession(restoring: l))
                }
            }
        }
    }

    /// Forgets results older than 24 hours.
    func closeExpired() {
        for s in sessions where s.isExpired { close(s) }
    }

    static func normalize(_ path: String) -> String { Scanner.canonicalPath(path) }

    func session(for path: String) -> ScanSession? {
        let p = Self.normalize(path)
        return sessions.first { $0.path == p }
    }

    /// The session for `path`: the existing one (scanning or done) unless `fresh`, in which case
    /// any existing one is discarded and a new scan starts. Nil if the path can't be read.
    func open(_ path: String, fresh: Bool) -> (session: ScanSession, isNew: Bool)? {
        let p = Self.normalize(path)
        if let s = session(for: p) {
            if !fresh && !s.isExpired { return (s, false) }
            close(s)
        }
        guard let s = ScanSession(path: p) else { return nil }
        s.onFinish = { [weak self] s in
            if s.state == .failed { self?.sessions.removeAll { $0 === s } }
        }
        sessions.insert(s, at: 0)
        s.begin()
        return (s, true)
    }

    /// Stops the scan if it's running and forgets the results.
    func close(_ s: ScanSession) {
        s.cancel()
        sessions.removeAll { $0 === s }
        if !s.isScanning, session(for: s.path) == nil { ScanArchive.delete(path: s.path) }
    }
}
