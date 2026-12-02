import Foundation
import Observation

/// One scanned location: a live scan while it runs, then its results, kept in memory until the
/// app quits, the location is rescanned, or the user closes it. Shared by all windows.
///
/// While scanning, the tree grows on the main thread: every refresh takes the directory reads
/// the scanner's workers have finished, attaches them, and recomputes sizes for just the parts
/// that changed. A directory loses its `.scanning` flag once everything under it has been read.
///
/// A directory that's still scanning keeps its children in a fixed order: finished items first,
/// in the order they finished (its own files, then each subfolder as it completes), followed by
/// the subfolders still being read. The treemap draws only the finished ones, in that order, so
/// a newly finished folder takes space from the "still scanning" block instead of moving others.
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
    @ObservationIgnored private let scanner: Scanner
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var lastRefresh = Date.distantPast
    @ObservationIgnored private var appliedFilter: FilterOptions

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

        // A disk is drawn at its full size from the start: free space, finished folders, and
        // (drawn by the layout) a "still scanning" block for the rest that shrinks as folders finish.
        if isVolume && root.kind == .directory, let fs = Scanner.freeSpaceNode(forVolume: self.path) {
            fs.parent = root
            root.children.append(fs)
        }
        root.markDirty()
        root.applyFilters(appliedFilter)
    }

    func begin() {
        timer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        timer?.tolerance = 0.03
        let scanner = scanner
        Task { [weak self] in
            let r = await scanner.scan()
            self?.finish(r)
        }
    }

    func cancel() {
        guard isScanning else { return }
        scanner.cancel()
        timer?.invalidate()
        timer = nil
        state = .cancelled
    }

    private func tick() {
        progress = scanner.snapshot
        // Refresh sooner the first time so something shows up right away.
        let interval = treeVersion < 2 ? 0.3 : Self.refreshInterval
        if Date().timeIntervalSince(lastRefresh) >= interval { refresh() }
    }

    /// Attaches the directory reads finished since the last refresh and recomputes sizes.
    private func refresh() {
        lastRefresh = Date()
        let (reads, _) = scanner.takeReads()
        guard !reads.isEmpty else { return }
        let t0 = CFAbsoluteTimeGetCurrent()
        for r in reads { apply(r) }
        applyCurrentFilters()
        if ProcessInfo.processInfo.environment["SG_TRACE"] != nil {
            print(String(format: "refresh: %d reads in %.1fms", reads.count, (CFAbsoluteTimeGetCurrent() - t0) * 1000))
        }
    }

    private func apply(_ read: Scanner.DirectoryRead) {
        let dir = read.node
        if !read.ok { dir.flags.insert([.unreadable, .restricted]) }
        // Files are finished as soon as they're read: largest first, then the subfolders.
        var files: [FileNode] = []
        var dirs: [FileNode] = []
        for c in read.children {
            if c.kind == .directory { dirs.append(c) } else { files.append(c) }
        }
        files.sort { $0.size > $1.size }
        let subdirs = Int32(dirs.count)
        dir.children.append(contentsOf: files)
        dir.children.append(contentsOf: dirs)
        dir.pendingSubdirs = subdirs
        dir.markDirty()
        if subdirs == 0 { complete(dir) }
    }

    /// Marks a fully read directory done, and any ancestors that were only waiting on it.
    private func complete(_ dir: FileNode) {
        var n = dir
        while true {
            n.flags.remove(.scanning)
            n.markDirty()  // so it gets sorted by size now that it's whole
            guard let p = n.parent else { return }
            // Move it to the end of the parent's finished items (unfinished ones sit at the tail).
            let boundary = p.children.count - Int(p.pendingSubdirs)
            if let i = p.children[boundary...].firstIndex(where: { $0 === n }), i != boundary {
                p.children.remove(at: i)
                p.children.insert(n, at: boundary)
            }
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
        root.markDirty()
        progress = scanner.snapshot
        result = ScanResult(root: root, rootPath: path, isVolume: isVolume,
                            fileCount: r.fileCount, dirCount: r.dirCount, unreadableCount: r.unreadableCount,
                            duration: r.duration, date: r.date, appliedFilter: appliedFilter)
        state = .done
        applyCurrentFilters()
        RecentsStore.shared.record(path: path, size: root.size, fileCount: root.fileCount, date: r.date)
        onFinish?(self)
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

    private init() {}

    static func normalize(_ path: String) -> String {
        let p = (((path as NSString).resolvingSymlinksInPath) as NSString).standardizingPath
        return p.isEmpty ? "/" : p
    }

    func session(for path: String) -> ScanSession? {
        let p = Self.normalize(path)
        return sessions.first { $0.path == p }
    }

    /// The session for `path`: the existing one (scanning or done) unless `fresh`, in which case
    /// any existing one is discarded and a new scan starts. Nil if the path can't be read.
    func open(_ path: String, fresh: Bool) -> (session: ScanSession, isNew: Bool)? {
        let p = Self.normalize(path)
        if let s = session(for: p) {
            if !fresh { return (s, false) }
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
    }
}
