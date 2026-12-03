import Foundation
import Darwin

struct ScanProgress: Sendable {
    var files = 0
    var dirs = 0
    var bytes: Int64 = 0
    var currentPath = ""
}

/// A folder the scanner wasn't allowed to open (or that vanished), and why.
struct UnreadableFolder: Sendable, Hashable {
    enum Reason: Int, CaseIterable, Sendable {
        /// EPERM: macOS privacy protection (TCC); Full Disk Access unlocks these.
        case privacy
        /// EACCES: file permissions, e.g. folders only root may read.
        case permissions
        /// ENOENT / ENOTDIR: removed or replaced between listing and reading.
        case vanished
        case other

        init(errno e: Int32) {
            switch e {
            case EPERM: self = .privacy
            case EACCES: self = .permissions
            case ENOENT, ENOTDIR: self = .vanished
            default: self = .other
            }
        }
    }

    let path: String
    let reason: Reason
}

struct ScanResult: @unchecked Sendable {
    let root: FileNode
    let rootPath: String
    let isVolume: Bool
    let fileCount: Int
    let dirCount: Int
    let unreadableCount: Int
    /// The folders behind `unreadableCount` (at most `Scanner.maxUnreadableListed`).
    let unreadable: [UnreadableFolder]
    let duration: TimeInterval
    let date: Date
    let appliedFilter: FilterOptions
}

/// Multi-threaded directory scanner. Worker threads pull directories off a shared stack,
/// read them with readdir/fstatat, and push subdirectories back. Sizes are allocated
/// sizes (st_blocks), hard links are counted once, and other mount points are skipped.
///
/// In **live** mode the workers never modify a node that's already part of the tree: each
/// directory read is queued as a `DirectoryRead` and the main thread attaches it (see
/// `ScanSession`), so the tree can be drawn and explored while the scan runs. Otherwise the
/// workers build the tree directly and `scan()` returns it finished (rescans, `--bench`).
final class Scanner: @unchecked Sendable {
    let rootPath: String
    let isVolume: Bool
    let live: Bool
    /// The tree's root, or nil if the path can't be read.
    let root: FileNode?
    /// For volume scans: used bytes on the volume, for a progress estimate.
    let estimatedTotal: Int64?

    struct DirectoryRead {
        let node: FileNode
        let children: [FileNode]
        let ok: Bool
        /// Ignored mid-scan, so it wasn't read (children is empty).
        var skipped = false
    }

    private let filter: FilterOptions
    private let lock = NSCondition()
    private var stack: [(FileNode, String)] = []
    private var active = 0
    private var progress = ScanProgress()
    private var unreadable = 0
    private var unreadableList: [UnreadableFolder] = []
    static let maxUnreadableListed = 5000
    private var cancelled = false
    private var reads: [DirectoryRead] = []
    /// Live mode: folders ignored during the scan. They (and everything under them) aren't read.
    private var skipped: [String] = []
    private let skipPaths: Set<String>
    private let myUID = getuid()

    private struct Inode: Hashable { let dev: Int32; let ino: UInt64 }
    private let inodeLock = NSLock()
    private var seenInodes = Set<Inode>()

    init(path: String, filter: FilterOptions, live: Bool = false) {
        let p = Scanner.canonicalPath(path)
        rootPath = p
        self.filter = filter
        self.live = live
        let mounts = Scanner.mountPoints()
        isVolume = mounts.contains(p)
        var skip = mounts
        skip.remove(p)
        // These never hold user data and can be huge or slow (devfs, autofs).
        skip.formUnion(["/dev", "/net", "/home", "/System/Volumes"])
        skip.remove(p)
        skipPaths = skip
        if isVolume,
           let v = try? URL(fileURLWithPath: p).resourceValues(forKeys: [.volumeTotalCapacityKey, .volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey]),
           let total = v.volumeTotalCapacity {
            estimatedTotal = max(0, Int64(total) - VolumeInfo.freeSpace(v))
        } else {
            estimatedTotal = nil
        }

        var st = stat()
        if lstat(p, &st) == 0 {
            var flags: FileNode.Flags = []
            let lastComponent = (p as NSString).lastPathComponent
            if lastComponent.hasPrefix(".") { flags.insert(.hidden) }
            if st.st_uid != getuid() { flags.insert(.restricted) }
            if Scanner.isPackage(lastComponent) { flags.insert(.package) }
            let mtime = TimeInterval(st.st_mtimespec.tv_sec)
            if (st.st_mode & S_IFMT) == S_IFDIR {
                if live { flags.insert(.scanning) }
                root = FileNode(name: p, kind: .directory, flags: flags, modified: mtime)
            } else {
                root = FileNode(name: p, kind: .file, flags: flags, size: Int64(st.st_blocks) * 512, modified: mtime)
            }
        } else {
            root = nil
        }
    }

    var snapshot: ScanProgress {
        lock.lock(); defer { lock.unlock() }
        return progress
    }

    /// Live mode: directory reads finished since the last call, in the order they happened
    /// (a directory's read always comes before its subdirectories' reads).
    /// Also returns the bytes counted so far, which matches exactly the reads taken up to now.
    func takeReads() -> ([DirectoryRead], Int64) {
        lock.lock(); defer { lock.unlock() }
        let r = reads
        reads = []
        return (r, progress.bytes)
    }

    /// A Free Space node for a volume root, or nil.
    static func freeSpaceNode(forVolume path: String) -> FileNode? {
        guard let v = try? URL(fileURLWithPath: path).resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey])
        else { return nil }
        let free = VolumeInfo.freeSpace(v)
        return free > 0 ? FileNode(name: "Free Space", kind: .freeSpace, size: free) : nil
    }

    func cancel() {
        lock.lock()
        cancelled = true
        lock.broadcast()
        lock.unlock()
    }

    /// Live mode: stop reading `path` and everything under it (it was ignored mid-scan).
    /// Folders already read stay as they are.
    func skip(_ path: String) {
        lock.lock()
        skipped.append(path)
        lock.unlock()
    }

    /// Live mode: read `path` after all (it was un-ignored mid-scan). Anything already skipped
    /// stays skipped; the window reads it again once the scan is done.
    func unskip(_ path: String) {
        lock.lock()
        skipped.removeAll { $0 == path }
        lock.unlock()
    }

    private func isSkipped(_ path: String) -> Bool {
        skipped.contains { path == $0 || path.hasPrefix($0 == "/" ? "/" : $0 + "/") }
    }

    var isCancelled: Bool {
        lock.lock(); defer { lock.unlock() }
        return cancelled
    }

    /// Runs the scan on a dedicated thread (large stack for the recursive passes).
    func scan() async -> ScanResult? {
        await withCheckedContinuation { (cont: CheckedContinuation<ScanResult?, Never>) in
            let t = Thread { cont.resume(returning: self.run()) }
            t.stackSize = 256 << 20
            t.qualityOfService = .userInitiated
            t.name = "Scanner"
            t.start()
        }
    }

    /// Returns nil if the scan was cancelled or the path can't be read. In live mode the
    /// returned tree is not yet sized or filtered: the caller finishes applying `takeReads()`.
    private func run() -> ScanResult? {
        let start = Date()
        guard let root else { return nil }

        if root.kind == .directory {
            stack = [(root, rootPath)]
            let workers = max(2, min(ProcessInfo.processInfo.activeProcessorCount, 8))
            let group = DispatchGroup()
            for _ in 0..<workers {
                group.enter()
                let t = Thread { [self] in
                    worker()
                    group.leave()
                }
                t.stackSize = 4 << 20
                t.qualityOfService = .userInitiated
                t.start()
            }
            group.wait()
        } else {
            lock.lock()
            progress.files = 1
            progress.bytes = root.size
            lock.unlock()
        }
        if isCancelled { return nil }

        if !live {
            if isVolume, let fs = Scanner.freeSpaceNode(forVolume: rootPath) {
                fs.parent = root
                root.children.append(fs)
            }
            root.applyFilters(filter)  // also totals directory sizes
        }

        lock.lock(); defer { lock.unlock() }
        return ScanResult(root: root, rootPath: rootPath, isVolume: isVolume,
                          fileCount: progress.files, dirCount: progress.dirs,
                          unreadableCount: unreadable, unreadable: unreadableList, duration: Date().timeIntervalSince(start),
                          date: Date(), appliedFilter: filter)
    }

    private func worker() {
        while true {
            lock.lock()
            while stack.isEmpty && active > 0 && !cancelled { lock.wait() }
            if cancelled || (stack.isEmpty && active == 0) {
                lock.broadcast()
                lock.unlock()
                return
            }
            let (node, path) = stack.removeLast()
            if live && !skipped.isEmpty && isSkipped(path) {
                reads.append(DirectoryRead(node: node, children: [], ok: true, skipped: true))
                if stack.isEmpty && active == 0 { lock.broadcast() }
                lock.unlock()
                continue
            }
            active += 1
            progress.currentPath = path
            lock.unlock()

            var subdirs: [(FileNode, String)] = []
            let (children, files, bytes, err) = readDirectory(path: path, parent: node, subdirs: &subdirs)
            let ok = err == 0
            if !live {
                node.children = children
                if !ok { node.flags.insert([.unreadable, .restricted]) }
            }

            lock.lock()
            active -= 1
            // Queue the read before its subdirectories can be picked up, so reads stay in order.
            if live { reads.append(DirectoryRead(node: node, children: children, ok: ok)) }
            stack.append(contentsOf: subdirs)
            progress.files += files
            progress.dirs += 1
            progress.bytes += bytes
            if !ok {
                unreadable += 1
                if unreadableList.count < Scanner.maxUnreadableListed {
                    unreadableList.append(UnreadableFolder(path: path, reason: .init(errno: err)))
                }
            }
            if !subdirs.isEmpty || active == 0 { lock.broadcast() }
            lock.unlock()
        }
    }

    /// Reads one directory; the last value is 0, or the errno if it couldn't be opened.
    /// Must not modify `parent`: in live mode the main thread may be reading it.
    private func readDirectory(path: String, parent node: FileNode,
                               subdirs: inout [(FileNode, String)]) -> ([FileNode], Int, Int64, Int32) {
        guard let dir = opendir(path) else { return ([], 0, 0, errno) }
        defer { closedir(dir) }
        let fd = dirfd(dir)
        let prefix = path == "/" ? "/" : path + "/"
        var children: [FileNode] = []
        var files = 0
        var bytes: Int64 = 0

        while let ent = readdir(dir) {
            let namlen = Int(ent.pointee.d_namlen)
            let isDot = withUnsafeBytes(of: &ent.pointee.d_name) { raw -> Bool in
                (namlen == 1 && raw[0] == 46) || (namlen == 2 && raw[0] == 46 && raw[1] == 46)
            }
            if isDot { continue }

            var st = stat()
            let (name, ok) = withUnsafePointer(to: &ent.pointee.d_name) { p -> (String, Bool) in
                p.withMemoryRebound(to: CChar.self, capacity: namlen + 1) { c in
                    let r = fstatat(fd, c, &st, AT_SYMLINK_NOFOLLOW)
                    return (String(cString: c), r == 0)
                }
            }
            guard ok else { continue }

            let type = st.st_mode & S_IFMT
            var flags: FileNode.Flags = []
            if name.hasPrefix(".") || (st.st_flags & UInt32(UF_HIDDEN)) != 0 { flags.insert(.hidden) }
            if st.st_uid != myUID { flags.insert(.restricted) }
            let mtime = TimeInterval(st.st_mtimespec.tv_sec)

            if type == S_IFDIR {
                let childPath = prefix + name
                if skipPaths.contains(childPath) { continue }
                if Scanner.isPackage(name) { flags.insert(.package) }
                if live { flags.insert(.scanning) }
                let child = FileNode(name: name, kind: .directory, flags: flags, modified: mtime)
                child.parent = node
                children.append(child)
                subdirs.append((child, childPath))
            } else if type == S_IFREG {
                var size = Int64(st.st_blocks) * 512
                if st.st_nlink > 1 {
                    let key = Inode(dev: st.st_dev, ino: st.st_ino)
                    inodeLock.lock()
                    let inserted = seenInodes.insert(key).inserted
                    inodeLock.unlock()
                    if !inserted { size = 0 }
                }
                let child = FileNode(name: name, kind: .file, flags: flags, size: size, modified: mtime)
                child.parent = node
                children.append(child)
                files += 1
                bytes += size
            }
            // Symlinks, sockets, devices etc. are ignored.
        }
        return (children, files, bytes, 0)
    }

    // MARK: - Helpers

    static let packageExtensions: Set<String> = [
        "app", "bundle", "framework", "plugin", "kext", "photoslibrary", "xcodeproj", "xcworkspace",
        "pkg", "mpkg", "rtfd", "prefpane", "appex", "xpc", "musiclibrary", "logicx", "band",
        "imovielibrary", "tvlibrary", "photolibrary", "sparsebundle", "xcarchive", "playground",
        "docc", "fcpbundle", "aplibrary", "qlgenerator", "mdimporter", "saver", "wdgt", "lpdf",
        "pages", "numbers", "key", "theater", "xcassets", "scnassets", "dSYM", "dsym", "vst", "vst3", "component",
    ]

    /// The real path with symlinks resolved. Unlike NSString's `standardizingPath` and
    /// `resolvingSymlinksInPath`, this keeps `/private` (so `/private/var` doesn't become the
    /// `/var` symlink).
    static func canonicalPath(_ path: String) -> String {
        let expanded = (path as NSString).expandingTildeInPath
        if let r = realpath(expanded, nil) {
            defer { free(r) }
            return String(cString: r)
        }
        let p = (expanded as NSString).standardizingPath
        return p.isEmpty ? "/" : p
    }

    static func isPackage(_ name: String) -> Bool {
        guard let dot = name.lastIndex(of: "."), dot != name.startIndex else { return false }
        return packageExtensions.contains(name[name.index(after: dot)...].lowercased())
    }

    static func mountPoints() -> Set<String> {
        var result = Set<String>()
        var buf: UnsafeMutablePointer<statfs>?
        let n = getmntinfo(&buf, MNT_NOWAIT)
        guard n > 0, let buf else { return ["/"] }
        for i in 0..<Int(n) {
            var m = buf[i].f_mntonname
            let s = withUnsafePointer(to: &m) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXPATHLEN)) { String(cString: $0) }
            }
            result.insert(s)
        }
        return result
    }
}
