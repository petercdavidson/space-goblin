import Foundation
import Darwin

struct ScanProgress: Sendable {
    var files = 0
    var dirs = 0
    var bytes: Int64 = 0
    var currentPath = ""
    /// Set when one folder has been taking a while (e.g. tens of thousands of files on a slow
    /// network drive): `currentPath` is that folder and this is how many items of it have been
    /// read so far.
    var currentPathItems: Int?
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
        /// Skipped with Skip This Folder while it was being read.
        case skipped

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
    /// False for a scan that was stopped before it finished (some folders weren't read yet).
    var isComplete = true
}

/// Multi-threaded directory scanner. Worker threads pull directories off a shared stack,
/// read them with getattrlistbulk (names and attributes in batches, which matters on network
/// drives, where a separate stat per file is a round trip to the server), and push
/// subdirectories back. Sizes are allocated sizes, hard links are counted once, and other
/// mount points are skipped. Online-only files (cloud placeholders, e.g. Dropbox or iCloud Drive
/// files that aren't downloaded) take no space, so their size is 0; their full size is kept in
/// `onlineSize`. Reading a folder never downloads file contents, though a cloud folder that
/// hasn't been listed on this Mac yet gets its listing fetched from the server.
///
/// A folder read in progress reports its counts every so often, so the progress line moves
/// during a huge folder, and a cancel or an ignore stops it partway.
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

    struct Inode: Hashable { let dev: Int32; let ino: UInt64 }
    private let inodeLock = NSLock()
    private var seenInodes = Set<Inode>()
    /// Resumed scans: the folders still to read (instead of starting at the root).
    private var initialStack: [(FileNode, String)]?

    /// The folder each worker is reading right now (by worker slot), with its counts so far.
    private struct InFlight {
        let path: String
        let start: UInt64
        var items = 0
        var files = 0
        var bytes: Int64 = 0
    }
    private var inFlight: [InFlight?] = []
    /// A folder read that has taken this long is named, with its item count, in the progress line.
    static let longReadNanos: UInt64 = 2_000_000_000
    /// How often a folder read in progress reports its counts and checks for a cancel or ignore.
    private static let checkpointNanos: UInt64 = 200_000_000
    private static let bulkBufferSize = 256 << 10
    /// `SG_POSIX_READ=1` reads folders with readdir + fstatat instead (for comparing the two).
    private static let forcePOSIX = ProcessInfo.processInfo.environment["SG_POSIX_READ"] != nil

    /// Self-test only: a pause after each entry, to make a folder read as slow as on a network drive.
    nonisolated(unsafe) static var testEntryDelay: useconds_t = 0

    private static func now() -> UInt64 { clock_gettime_nsec_np(CLOCK_UPTIME_RAW) }

    init(path: String, filter: FilterOptions, live: Bool = false) {
        let p = Scanner.canonicalPath(path)
        rootPath = p
        self.filter = filter
        self.live = live
        let mounts = Scanner.mountPoints()
        isVolume = mounts.contains(p)
        skipPaths = Scanner.skipPaths(for: p, mounts: mounts)
        estimatedTotal = isVolume ? Scanner.usedSpace(onVolume: p) : nil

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
                if st.st_flags & UInt32(SF_DATALESS) != 0 { root?.onlineSize = max(0, Int64(st.st_size)) }
            }
        } else {
            root = nil
        }
    }

    /// Carries on a stopped live scan: reads the folders in `pending` (unread folders of the
    /// existing tree under `root`), counting on from `progress` and the unreadable folders so far.
    init(resuming root: FileNode, pending: [(FileNode, String)], isVolume: Bool, filter: FilterOptions,
         progress: ScanProgress, unreadableCount: Int, unreadable: [UnreadableFolder], hardLinks: Set<Inode>) {
        rootPath = root.name  // the root node's name is its full path
        self.root = root
        self.isVolume = isVolume
        self.filter = filter
        live = true
        skipPaths = Scanner.skipPaths(for: rootPath, mounts: Scanner.mountPoints())
        estimatedTotal = isVolume ? Scanner.usedSpace(onVolume: rootPath) : nil
        initialStack = pending
        self.progress = ScanProgress(files: progress.files, dirs: progress.dirs, bytes: progress.bytes)
        self.unreadable = unreadableCount
        unreadableList = unreadable
        seenInodes = hardLinks
    }

    /// Other mount points, plus places that never hold user data and can be huge or slow.
    private static func skipPaths(for p: String, mounts: Set<String>) -> Set<String> {
        var skip = mounts
        skip.formUnion(["/dev", "/net", "/home", "/System/Volumes"])  // devfs, autofs
        skip.remove(p)
        return skip
    }

    /// Bytes in use on a volume (the target for a disk scan's progress bar).
    static func usedSpace(onVolume p: String) -> Int64? {
        guard let v = try? URL(fileURLWithPath: p).resourceValues(forKeys: [.volumeTotalCapacityKey, .volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey]),
              let total = v.volumeTotalCapacity else { return nil }
        return max(0, Int64(total) - VolumeInfo.freeSpace(v))
    }

    /// Counts and unreadable folders of the folders read so far (not counting reads in progress),
    /// for keeping a stopped scan's results.
    var readSoFar: (progress: ScanProgress, unreadableCount: Int, unreadable: [UnreadableFolder]) {
        lock.lock(); defer { lock.unlock() }
        return (ScanProgress(files: progress.files, dirs: progress.dirs, bytes: progress.bytes), unreadable, unreadableList)
    }

    /// Hard links counted so far (so a resumed scan doesn't count them again).
    var hardLinks: Set<Inode> {
        inodeLock.lock(); defer { inodeLock.unlock() }
        return seenInodes
    }

    /// Progress for display: finished folders plus what's been read so far of the ones in
    /// progress. If one of those has been going a while, it's named as the current path.
    var snapshot: ScanProgress {
        lock.lock(); defer { lock.unlock() }
        var p = progress
        let now = Scanner.now()
        var longest: InFlight?
        for case let f? in inFlight {
            p.files += f.files
            p.bytes += f.bytes
            if now &- f.start >= Scanner.longReadNanos, f.start < (longest?.start ?? .max) { longest = f }
        }
        if let longest {
            p.currentPath = longest.path
            p.currentPathItems = longest.items
        }
        return p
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
            stack = initialStack ?? [(root, rootPath)]
            let workers = max(2, min(ProcessInfo.processInfo.activeProcessorCount, 8))
            inFlight = Array(repeating: nil, count: workers)
            let group = DispatchGroup()
            for slot in 0..<workers {
                group.enter()
                let t = Thread { [self] in
                    worker(slot: slot)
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

    private func worker(slot: Int) {
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: Scanner.bulkBufferSize, alignment: 16)
        defer { buffer.deallocate() }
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
            inFlight[slot] = InFlight(path: path, start: Scanner.now())
            lock.unlock()

            let l = readDirectory(path: path, parent: node, slot: slot, buffer: buffer)

            lock.lock()
            active -= 1
            inFlight[slot] = nil
            if l.stopped {
                // Cancelled, or ignored partway: drop what was read of it.
                if live && !cancelled { reads.append(DirectoryRead(node: node, children: [], ok: true, skipped: true)) }
                if active == 0 { lock.broadcast() }
                lock.unlock()
                continue
            }
            let ok = l.err == 0
            if !live {
                node.children = l.children
                if !ok { node.flags.insert([.unreadable, .restricted]) }
            }
            // Queue the read before its subdirectories can be picked up, so reads stay in order.
            if live { reads.append(DirectoryRead(node: node, children: l.children, ok: ok)) }
            stack.append(contentsOf: l.subdirs)
            progress.files += l.files
            progress.dirs += 1
            progress.bytes += l.bytes
            if !ok {
                unreadable += 1
                if unreadableList.count < Scanner.maxUnreadableListed {
                    unreadableList.append(UnreadableFolder(path: path, reason: .init(errno: l.err)))
                }
            }
            if !l.subdirs.isEmpty || active == 0 { lock.broadcast() }
            lock.unlock()
        }
    }

    /// One folder's contents, as read by `readDirectory`.
    private struct Listing {
        var children: [FileNode] = []
        var subdirs: [(FileNode, String)] = []
        var files = 0
        var bytes: Int64 = 0
        /// 0, or the errno if the folder couldn't be opened.
        var err: Int32 = 0
        /// The read was stopped partway (cancelled, or the folder was ignored).
        var stopped = false
        /// When to next report counts and check for a stop.
        var nextCheckpoint = Scanner.now() + Scanner.checkpointNanos
    }

    /// One directory entry's attributes, from either way of reading a folder.
    private struct Entry {
        enum Kind { case directory, file, other }
        var kind: Kind
        var hidden: Bool  // UF_HIDDEN
        var uid: uid_t
        var mtime: Int
        var size: Int64
        /// Full (logical) size, for online-only files.
        var logicalSize: Int64 = 0
        /// SF_DATALESS: an online-only placeholder whose contents aren't on this Mac.
        var dataless = false
        var links: UInt32
        var dev: Int32
        var ino: UInt64
    }

    /// Reads one directory. Must not modify `parent`: in live mode the main thread may be reading it.
    private func readDirectory(path: String, parent: FileNode, slot: Int,
                               buffer: UnsafeMutableRawPointer) -> Listing {
        var l = Listing()
        if !Scanner.forcePOSIX {
            let fd = open(path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
            guard fd >= 0 else { l.err = errno; return l }
            let supported = readBulk(fd: fd, path: path, parent: parent, slot: slot, buffer: buffer, into: &l)
            close(fd)
            if supported { return l }
            l = Listing()
        }
        readPOSIX(path: path, parent: parent, slot: slot, into: &l)
        return l
    }

    /// Adds an entry to the listing. Returns false if the read should stop.
    private func add(_ e: Entry, name: String, prefix: String, parent node: FileNode,
                     path: String, slot: Int, to l: inout Listing) -> Bool {
        var flags: FileNode.Flags = []
        if name.hasPrefix(".") || e.hidden { flags.insert(.hidden) }
        if e.uid != myUID { flags.insert(.restricted) }
        let mtime = TimeInterval(e.mtime)

        switch e.kind {
        case .directory:
            let childPath = prefix + name
            if skipPaths.contains(childPath) { break }
            if Scanner.isPackage(name) { flags.insert(.package) }
            if live { flags.insert(.scanning) }
            let child = FileNode(name: name, kind: .directory, flags: flags, modified: mtime)
            child.parent = node
            l.children.append(child)
            l.subdirs.append((child, childPath))
        case .file:
            var size = e.size
            var online = e.dataless ? max(0, e.logicalSize) : 0
            if e.links > 1 {
                let key = Inode(dev: e.dev, ino: e.ino)
                inodeLock.lock()
                let inserted = seenInodes.insert(key).inserted
                inodeLock.unlock()
                if !inserted { size = 0; online = 0 }
            }
            let child = FileNode(name: name, kind: .file, flags: flags, size: size, modified: mtime)
            child.onlineSize = online
            child.parent = node
            l.children.append(child)
            l.files += 1
            l.bytes += size
        case .other:
            break  // Symlinks, sockets, devices etc. are ignored.
        }

        if Scanner.testEntryDelay > 0 { usleep(Scanner.testEntryDelay) }
        guard Scanner.now() >= l.nextCheckpoint else { return true }
        l.nextCheckpoint = Scanner.now() + Scanner.checkpointNanos
        return !checkpoint(slot: slot, path: path, l)
    }

    /// Publishes a read's counts so far; returns true if it should stop (the scan was cancelled,
    /// or the folder was ignored).
    private func checkpoint(slot: Int, path: String, _ l: Listing) -> Bool {
        lock.lock(); defer { lock.unlock() }
        inFlight[slot]?.items = l.children.count
        inFlight[slot]?.files = l.files
        inFlight[slot]?.bytes = l.bytes
        return cancelled || (live && !skipped.isEmpty && isSkipped(path))
    }

    private static let bulkAttributes: attrlist = {
        var a = attrlist()
        a.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
        a.commonattr = attrgroup_t(truncatingIfNeeded: ATTR_CMN_RETURNED_ATTRS) | attrgroup_t(ATTR_CMN_ERROR)
            | attrgroup_t(ATTR_CMN_NAME) | attrgroup_t(ATTR_CMN_DEVID) | attrgroup_t(ATTR_CMN_OBJTYPE)
            | attrgroup_t(ATTR_CMN_MODTIME) | attrgroup_t(ATTR_CMN_OWNERID) | attrgroup_t(ATTR_CMN_FLAGS)
            | attrgroup_t(ATTR_CMN_FILEID)
        a.fileattr = attrgroup_t(ATTR_FILE_LINKCOUNT) | attrgroup_t(ATTR_FILE_TOTALSIZE) | attrgroup_t(ATTR_FILE_ALLOCSIZE)
        return a
    }()

    /// Reads a folder with getattrlistbulk. Returns false if the file system doesn't support it
    /// (nothing has been read then).
    private func readBulk(fd: Int32, path: String, parent: FileNode, slot: Int,
                          buffer: UnsafeMutableRawPointer, into l: inout Listing) -> Bool {
        var attrs = Scanner.bulkAttributes
        let prefix = path == "/" ? "/" : path + "/"
        var first = true
        while true {
            let n = getattrlistbulk(fd, &attrs, buffer, Scanner.bulkBufferSize, 0)
            if n < 0 {
                if first && (errno == ENOTSUP || errno == EINVAL) { return false }
                break  // Like readdir: an error partway ends the listing.
            }
            first = false
            if n == 0 { break }
            var entry = UnsafeRawPointer(buffer)
            for _ in 0..<n {
                let length = Int(entry.loadUnaligned(as: UInt32.self))
                defer { entry += length }
                var p = entry + 4
                let returned = p.loadUnaligned(as: attribute_set_t.self)
                p += MemoryLayout<attribute_set_t>.size
                let common = returned.commonattr
                func has(_ bit: Int32) -> Bool { common & attrgroup_t(bit) != 0 }
                func take<T>(_: T.Type) -> T {
                    let v = p.loadUnaligned(as: T.self)
                    p += MemoryLayout<T>.size
                    return v
                }

                var error: UInt32 = 0
                if has(ATTR_CMN_ERROR) { error = take(UInt32.self) }
                guard has(ATTR_CMN_NAME) else { continue }
                let nameRef = p.loadUnaligned(as: attrreference_t.self)
                let name = String(cString: (p + Int(nameRef.attr_dataoffset)).assumingMemoryBound(to: CChar.self))
                p += MemoryLayout<attrreference_t>.size
                if error != 0 { continue }  // Like a failed fstatat: leave it out.

                var e = Entry(kind: .other, hidden: false, uid: 0, mtime: 0, size: 0, links: 1, dev: 0, ino: 0)
                if has(ATTR_CMN_DEVID) { e.dev = take(Int32.self) }
                if has(ATTR_CMN_OBJTYPE) {
                    switch take(UInt32.self) {
                    case VDIR.rawValue: e.kind = .directory
                    case VREG.rawValue: e.kind = .file
                    default: break
                    }
                }
                if has(ATTR_CMN_MODTIME) { e.mtime = take(timespec.self).tv_sec }
                if has(ATTR_CMN_OWNERID) { e.uid = take(uid_t.self) }
                if has(ATTR_CMN_FLAGS) {
                    let f = take(UInt32.self)
                    e.hidden = f & UInt32(UF_HIDDEN) != 0
                    e.dataless = f & UInt32(SF_DATALESS) != 0
                }
                if has(ATTR_CMN_FILEID) { e.ino = take(UInt64.self) }
                let file = returned.fileattr
                // Returned in bit order: link count, total (logical) size, allocated size.
                if file & attrgroup_t(ATTR_FILE_LINKCOUNT) != 0 { e.links = take(UInt32.self) }
                if file & attrgroup_t(ATTR_FILE_TOTALSIZE) != 0 { e.logicalSize = take(Int64.self) }
                if file & attrgroup_t(ATTR_FILE_ALLOCSIZE) != 0 { e.size = take(Int64.self) }

                if !add(e, name: name, prefix: prefix, parent: parent, path: path, slot: slot, to: &l) {
                    l.stopped = true
                    return true
                }
            }
        }
        return true
    }

    /// Reads a folder with readdir + fstatat (file systems without getattrlistbulk).
    private func readPOSIX(path: String, parent: FileNode, slot: Int, into l: inout Listing) {
        guard let dir = opendir(path) else { l.err = errno; return }
        defer { closedir(dir) }
        let fd = dirfd(dir)
        let prefix = path == "/" ? "/" : path + "/"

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
            let e = Entry(kind: type == S_IFDIR ? .directory : type == S_IFREG ? .file : .other,
                          hidden: (st.st_flags & UInt32(UF_HIDDEN)) != 0, uid: st.st_uid,
                          mtime: st.st_mtimespec.tv_sec, size: Int64(st.st_blocks) * 512,
                          logicalSize: Int64(st.st_size), dataless: (st.st_flags & UInt32(SF_DATALESS)) != 0,
                          links: UInt32(st.st_nlink), dev: st.st_dev, ino: st.st_ino)
            if !add(e, name: name, prefix: prefix, parent: parent, path: path, slot: slot, to: &l) {
                l.stopped = true
                return
            }
        }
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
