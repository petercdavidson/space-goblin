import Foundation
import Darwin

struct ScanProgress: Sendable {
    var files = 0
    var dirs = 0
    var bytes: Int64 = 0
    var currentPath = ""
}

struct ScanResult: @unchecked Sendable {
    let root: FileNode
    let rootPath: String
    let isVolume: Bool
    let fileCount: Int
    let dirCount: Int
    let unreadableCount: Int
    let duration: TimeInterval
    let date: Date
    let appliedFilter: FilterOptions
}

/// Multi-threaded directory scanner. Worker threads pull directories off a shared stack,
/// read them with readdir/fstatat, and push subdirectories back. Sizes are allocated
/// sizes (st_blocks), hard links are counted once, and other mount points are skipped.
final class Scanner: @unchecked Sendable {
    let rootPath: String
    let isVolume: Bool
    /// For volume scans: used bytes on the volume, for a progress estimate.
    let estimatedTotal: Int64?

    private let filter: FilterOptions
    private let lock = NSCondition()
    private var stack: [(FileNode, String)] = []
    private var active = 0
    private var progress = ScanProgress()
    private var unreadable = 0
    private var cancelled = false
    private let skipPaths: Set<String>
    private let myUID = getuid()

    private struct Inode: Hashable { let dev: Int32; let ino: UInt64 }
    private let inodeLock = NSLock()
    private var seenInodes = Set<Inode>()

    init(path: String, filter: FilterOptions) {
        var p = (path as NSString).standardizingPath
        if p.isEmpty { p = "/" }
        rootPath = p
        self.filter = filter
        let mounts = Scanner.mountPoints()
        isVolume = mounts.contains(p)
        var skip = mounts
        skip.remove(p)
        // These never hold user data and can be huge or slow (devfs, autofs).
        skip.formUnion(["/dev", "/net", "/home", "/System/Volumes"])
        skip.remove(p)
        skipPaths = skip
        if isVolume,
           let v = try? URL(fileURLWithPath: p).resourceValues(forKeys: [.volumeTotalCapacityKey, .volumeAvailableCapacityKey]),
           let total = v.volumeTotalCapacity, let free = v.volumeAvailableCapacity {
            estimatedTotal = Int64(total - free)
        } else {
            estimatedTotal = nil
        }
    }

    var snapshot: ScanProgress {
        lock.lock(); defer { lock.unlock() }
        return progress
    }

    func cancel() {
        lock.lock()
        cancelled = true
        lock.broadcast()
        lock.unlock()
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

    private func run() -> ScanResult? {
        let start = Date()
        var st = stat()
        guard lstat(rootPath, &st) == 0 else { return nil }
        let root: FileNode
        var rootFlags: FileNode.Flags = []
        let lastComponent = (rootPath as NSString).lastPathComponent
        if lastComponent.hasPrefix(".") { rootFlags.insert(.hidden) }
        if st.st_uid != myUID { rootFlags.insert(.restricted) }
        if Scanner.isPackage(lastComponent) { rootFlags.insert(.package) }

        if (st.st_mode & S_IFMT) == S_IFDIR {
            root = FileNode(name: rootPath, kind: .directory, flags: rootFlags, modified: TimeInterval(st.st_mtimespec.tv_sec))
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
            root = FileNode(name: rootPath, kind: .file, flags: rootFlags,
                            size: Int64(st.st_blocks) * 512, modified: TimeInterval(st.st_mtimespec.tv_sec))
            progress.files = 1
        }
        if isCancelled { return nil }

        root.aggregate()

        if isVolume,
           let v = try? URL(fileURLWithPath: rootPath).resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey]) {
            let free = v.volumeAvailableCapacityForImportantUsage ?? Int64(v.volumeAvailableCapacity ?? 0)
            if free > 0 {
                let fs = FileNode(name: "Free Space", kind: .freeSpace, size: free)
                fs.parent = root
                root.children.append(fs)
            }
        }
        root.applyFilters(filter)

        lock.lock(); defer { lock.unlock() }
        return ScanResult(root: root, rootPath: rootPath, isVolume: isVolume,
                          fileCount: progress.files, dirCount: progress.dirs,
                          unreadableCount: unreadable, duration: Date().timeIntervalSince(start),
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
            active += 1
            progress.currentPath = path
            lock.unlock()

            var subdirs: [(FileNode, String)] = []
            let (files, bytes, ok) = readDirectory(node, path: path, subdirs: &subdirs)

            lock.lock()
            active -= 1
            stack.append(contentsOf: subdirs)
            progress.files += files
            progress.dirs += 1
            progress.bytes += bytes
            if !ok { unreadable += 1 }
            if !subdirs.isEmpty || active == 0 { lock.broadcast() }
            lock.unlock()
        }
    }

    private func readDirectory(_ node: FileNode, path: String, subdirs: inout [(FileNode, String)]) -> (Int, Int64, Bool) {
        guard let dir = opendir(path) else {
            node.flags.insert([.unreadable, .restricted])
            return (0, 0, false)
        }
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
        node.children = children
        return (files, bytes, true)
    }

    // MARK: - Helpers

    static let packageExtensions: Set<String> = [
        "app", "bundle", "framework", "plugin", "kext", "photoslibrary", "xcodeproj", "xcworkspace",
        "pkg", "mpkg", "rtfd", "prefpane", "appex", "xpc", "musiclibrary", "logicx", "band",
        "imovielibrary", "tvlibrary", "photolibrary", "sparsebundle", "xcarchive", "playground",
        "docc", "fcpbundle", "aplibrary", "qlgenerator", "mdimporter", "saver", "wdgt", "lpdf",
        "pages", "numbers", "key", "theater", "xcassets", "scnassets", "dSYM", "dsym", "vst", "vst3", "component",
    ]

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
