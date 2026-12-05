import Foundation
import Observation

/// One scanned location: a live scan while it runs, then its results, kept (and saved to disk,
/// see `ScanArchive`) until the location is rescanned, or until the user closes
/// it. Shared by all windows.
///
/// While scanning, the tree grows on the main thread: every refresh takes the directory reads
/// the scanner's workers have finished, attaches them, and recomputes sizes for just the parts
/// that changed. A directory loses its `.scanning` flag once everything under it has been read.
/// The treemap is a best guess from what's been read so far: folders are drawn at their size so
/// far, so the layout shifts as the scan goes and ends up as the final one.
///
/// A scan can be stopped partway: what it has read stays (and is saved), and the folders it
/// hadn't read yet keep the `.scanning` flag with no children, so it can be resumed later.
@Observable @MainActor
final class ScanSession: Identifiable {
    enum State { case scanning, stopped, done, failed, cancelled }

    let id = UUID()
    let path: String
    let root: FileNode
    let isVolume: Bool
    /// Volume scans: bytes in use on the volume, the target for the progress bar.
    let estimate: Int64?

    private(set) var state: State = .scanning
    private(set) var progress = ScanProgress()
    /// Bumped whenever the tree's sizes, order, or filtering change.
    private(set) var treeVersion = 0
    /// Bumped whenever what's in the tree changes (not just what's hidden): more of it read,
    /// or a folder rescanned.
    @ObservationIgnored private(set) var contentVersion = 0
    func contentDidChange() { contentVersion += 1 }
    private(set) var result: ScanResult?
    /// Stopped scans: how many folders haven't been read yet.
    private(set) var unreadFolderCount = 0

    var isScanning: Bool { state == .scanning }
    var isStopped: Bool { state == .stopped }
    /// Scanning, or stopped partway: some folders haven't been read.
    var isPartial: Bool { state == .scanning || state == .stopped }
    var displayName: String { root.displayName }

    /// Time spent scanning, across stops and resumes.
    var elapsed: TimeInterval { elapsedBefore + (isScanning ? Date().timeIntervalSince(segmentStart) : 0) }

    /// 0…1 for volume scans, nil when there's nothing to compare against.
    var fractionDone: Double? {
        guard isPartial, let estimate, estimate > 0 else { return nil }
        return min(Double(progress.bytes) / Double(estimate), 0.99)
    }

    @ObservationIgnored var onFinish: ((ScanSession) -> Void)?
    /// Nil for results restored from disk, and once a scan stops or finishes.
    @ObservationIgnored private var scanner: Scanner?
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var lastRefresh = Date.distantPast
    @ObservationIgnored private var appliedFilter: FilterOptions
    @ObservationIgnored private var segmentStart = Date()
    @ObservationIgnored private var elapsedBefore: TimeInterval = 0
    /// Hard links counted so far, handed to the scanner when a stopped scan resumes.
    @ObservationIgnored private var hardLinks = Set<Scanner.Inode>()
    /// Folders ignored mid-scan, so the scan stopped reading inside them.
    @ObservationIgnored private(set) var skipRoots: [FileNode] = []
    /// The folders under those that were left unread (each has the `.skipped` flag).
    @ObservationIgnored private var skippedNodes: [FileNode] = []
    /// Folders skipped with Skip This Folder (listed with the unreadable folders).
    @ObservationIgnored private var userSkipped: [UnreadableFolder] = []

    private var prefs: Preferences { .shared }

    /// How often the treemap is refreshed during a scan: the Live Map Updates setting, but never
    /// so often that redrawing the map would take more than about 40% of the time.
    private var refreshInterval: TimeInterval {
        max(prefs.liveUpdates.interval, 2.5 * TreemapNSView.recentRenderCost)
    }

    /// Returns nil if the path can't be read.
    init?(path: String) {
        // A new scan starts with the default hide rules (a rescan keeps the ones it had).
        Preferences.shared.adoptHideRules(for: Scanner.canonicalPath(path))
        let scanner = Scanner(path: path, filter: Preferences.shared.filter(for: Scanner.canonicalPath(path)), live: true)
        guard let root = scanner.root else { return nil }
        self.scanner = scanner
        self.path = scanner.rootPath
        self.root = root
        self.isVolume = scanner.isVolume
        self.estimate = scanner.estimatedTotal
        self.appliedFilter = Preferences.shared.filter(for: scanner.rootPath)

        // A disk is drawn at its full size from the start: what's been read, free space, and
        // (drawn by the layout) a "still scanning" block for the rest that shrinks as the scan goes.
        if isVolume && root.kind == .directory, let fs = Scanner.freeSpaceNode(forVolume: self.path) {
            fs.parent = root
            root.children.append(fs)
        }
        root.markDirty()
        root.applyFilters(appliedFilter)
    }

    /// Results saved by an earlier run of the app (finished, or stopped partway).
    init(restoring a: ScanArchive.Loaded) {
        scanner = nil
        path = a.path
        root = a.root
        isVolume = a.isVolume
        Preferences.shared.adoptHideRules(for: a.path)
        estimate = a.isComplete || !a.isVolume ? nil : Scanner.usedSpace(onVolume: a.path)
        appliedFilter = Preferences.shared.filter(for: a.path)
        if !a.isComplete { ScanSession.countPendingSubdirs(root) }
        root.applyFilters(appliedFilter)
        userSkipped = a.unreadable.filter { $0.reason == .skipped }
        elapsedBefore = a.duration
        result = ScanResult(root: root, rootPath: path, isVolume: isVolume,
                            fileCount: a.fileCount, dirCount: a.dirCount, unreadableCount: a.unreadableCount,
                            unreadable: a.unreadable, duration: a.duration, date: a.date, appliedFilter: appliedFilter,
                            isComplete: a.isComplete)
        progress = ScanProgress(files: a.fileCount, dirs: a.dirCount, bytes: root.size)
        state = a.isComplete ? .done : .stopped
        if !a.isComplete { unreadFolderCount = unreadFolders().count }
        treeVersion = 1
    }

    /// Partial trees from disk: each folder not fully read counts its subfolders not fully read,
    /// so `complete` works when the scan resumes.
    private static func countPendingSubdirs(_ n: FileNode) {
        guard n.isDirectory, n.flags.contains(.scanning) else { return }
        var pending: Int32 = 0
        for c in n.children where c.isDirectory && c.flags.contains(.scanning) {
            pending += 1
            countPendingSubdirs(c)
        }
        n.pendingSubdirs = pending
    }

    /// Results older than `ScanArchive.lifetime`.
    var isExpired: Bool {
        guard let result else { return false }
        return Date().timeIntervalSince(result.date) >= ScanArchive.lifetime
    }

    /// Saves the results to disk (after the scan, when it's stopped, and again when part of it is
    /// rescanned). With `wait`, returns once the file is written (when quitting).
    func save(wait: Bool = false) {
        if let result { ScanArchive.save(result, wait: wait) }
    }

    func begin() {
        guard let scanner else { return }
        segmentStart = Date()
        timer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        timer?.tolerance = 0.03
        Task { [weak self] in
            let r = await scanner.scan()
            // A scanner that was stopped (and maybe replaced by a resumed one) no longer counts.
            guard let self, self.scanner === scanner else { return }
            self.finish(r)
        }
    }

    /// Stops the scan and discards it (see `stop` to keep what it has read).
    func cancel() {
        guard isScanning else { return }
        scanner?.cancel()
        scanner = nil
        timer?.invalidate()
        timer = nil
        state = .cancelled
    }

    /// Stops the scan but keeps what it has read so far (saved, like finished results), so it can
    /// be looked at now and resumed later. Folders being read at that moment count as unread.
    func stop() {
        guard isScanning, let scanner else { return }
        scanner.cancel()
        timer?.invalidate()
        timer = nil
        refresh()  // everything read up to now
        let read = scanner.readSoFar
        hardLinks = scanner.hardLinks
        self.scanner = nil
        elapsedBefore += Date().timeIntervalSince(segmentStart)
        progress = read.progress
        state = .stopped
        result = ScanResult(root: root, rootPath: path, isVolume: isVolume,
                            fileCount: read.progress.files, dirCount: read.progress.dirs,
                            unreadableCount: read.unreadableCount + userSkipped.count,
                            unreadable: read.unreadable + userSkipped,
                            duration: elapsedBefore, date: Date(), appliedFilter: appliedFilter, isComplete: false)
        unreadFolderCount = unreadFolders().count
        applyCurrentFilters()
        save()
    }

    /// The folders a stopped scan hadn't read yet, with their paths.
    private func unreadFolders() -> [(FileNode, String)] {
        var pending: [(FileNode, String)] = []
        func collect(_ n: FileNode, _ p: String) {
            guard n.isDirectory, n.flags.contains(.scanning) else { return }
            if n.children.isEmpty {
                pending.append((n, p))
            } else {
                let prefix = p == "/" ? "/" : p + "/"
                for c in n.children { collect(c, prefix + c.name) }
            }
        }
        collect(root, path)
        return pending
    }

    /// Carries on a stopped scan, reading the folders it hadn't read yet.
    func resume() {
        guard state == .stopped else { return }
        let pending = unreadFolders()
        let earlier = result?.unreadable.filter { $0.reason != .skipped } ?? []
        let earlierCount = (result?.unreadableCount ?? 0) - userSkipped.count
        scanner = Scanner(resuming: root, pending: pending, isVolume: isVolume, filter: prefs.filter(for: path),
                          progress: progress, unreadableCount: max(earlierCount, earlier.count),
                          unreadable: earlier, hardLinks: hardLinks)
        result = nil
        state = .scanning
        // Folders hidden in the meantime are skipped, as when they're hidden mid-scan.
        func skipHidden(_ n: FileNode) {
            guard n.isDirectory, n.flags.contains(.scanning) else { return }
            if n.flags.contains(.excluded) { skip(n); return }
            for c in n.children { skipHidden(c) }
        }
        skipHidden(root)
        begin()
    }

    private func tick() {
        guard let scanner else { return }
        progress = scanner.snapshot
        // Refresh sooner the first time so something shows up right away.
        let interval = treeVersion < 2 ? 0.3 : refreshInterval
        if Date().timeIntervalSince(lastRefresh) >= interval { refresh() }
    }

    /// Attaches the directory reads finished since the last refresh and recomputes sizes.
    private func refresh() {
        lastRefresh = Date()
        guard let (reads, _) = scanner?.takeReads() else { return }
        guard !reads.isEmpty else { return }
        let t0 = CFAbsoluteTimeGetCurrent()
        for r in reads { apply(r) }
        contentVersion += 1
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

    /// Skip This Folder: stops reading a folder that's taking a long time (the rest of the scan
    /// goes on). Unlike hiding it, this is just for this scan; it's listed with the folders that
    /// couldn't be read, and a Rescan of the folder around it reads it later.
    func skipFolder(_ path: String) {
        guard isScanning, let scanner, !userSkipped.contains(where: { $0.path == path }) else { return }
        userSkipped.append(UnreadableFolder(path: path, reason: .skipped))
        scanner.skip(path)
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
        if !read.ok { dir.flags.insert(.unreadable) }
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

    /// A stopped scan: a folder that hadn't been (fully) read was rescanned and replaced by
    /// `node`, so its ancestors may be done now too. If that was the last of it, the results are
    /// complete.
    func didReadFully(_ node: FileNode) {
        guard state == .stopped, node.parent?.flags.contains(.scanning) == true else { return }
        node.flags.insert(.scanning)  // so complete() takes it off and counts it for the parent
        complete(node)
        unreadFolderCount = unreadFolders().count
        if !root.flags.contains(.scanning), let r = result {
            state = .done
            if isVolume { addUnaccountedSpace() }
            result = ScanResult(root: root, rootPath: path, isVolume: isVolume, fileCount: root.fileCount,
                                dirCount: r.dirCount, unreadableCount: r.unreadableCount, unreadable: r.unreadable,
                                duration: r.duration, date: r.date, appliedFilter: appliedFilter)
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
        scanner = nil
        elapsedBefore += Date().timeIntervalSince(segmentStart)
        root.flags.remove(.scanning)  // only matters for an empty folder
        root.applyFilters(prefs.filter(for: path), onlyDirty: true)  // bring root.size up to date
        if isVolume { addUnaccountedSpace() }
        root.markDirty()
        progress = ScanProgress(files: r.fileCount, dirs: r.dirCount, bytes: root.size)
        result = ScanResult(root: root, rootPath: path, isVolume: isVolume,
                            fileCount: r.fileCount, dirCount: r.dirCount,
                            unreadableCount: r.unreadableCount + userSkipped.count,
                            unreadable: r.unreadable + userSkipped,
                            duration: elapsedBefore, date: r.date, appliedFilter: appliedFilter)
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
        let f = prefs.filter(for: path)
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

    /// Brings back the saved results (decoded in the background).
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

    /// Forgets results older than `ScanArchive.lifetime` (no limit since 2.13).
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
