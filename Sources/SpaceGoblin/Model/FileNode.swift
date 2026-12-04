import Foundation

/// A node in the scanned file tree. Directories own their children; children point back
/// to their parent with an unowned reference (parents always outlive their children).
final class FileNode: @unchecked Sendable {
    enum Kind: UInt8 {
        case file
        case directory
        case freeSpace
        /// After a disk scan: space in use that the scan couldn't see (unreadable folders, swap,
        /// local snapshots, other system volumes).
        case unaccounted
    }

    struct Flags: OptionSet, Sendable {
        let rawValue: UInt8
        static let hidden = Flags(rawValue: 1 << 0)
        /// Owned by another user (typically root) or unreadable.
        static let restricted = Flags(rawValue: 1 << 1)
        static let package = Flags(rawValue: 1 << 2)
        /// A directory we were not allowed to open.
        static let unreadable = Flags(rawValue: 1 << 3)
        /// Hidden from the current view by the ignore settings (computed).
        static let excluded = Flags(rawValue: 1 << 4)
        /// Live scan: this node or something below it changed since sizes were last computed.
        static let dirty = Flags(rawValue: 1 << 5)
        /// Live scan: a directory whose contents haven't all been read yet.
        static let scanning = Flags(rawValue: 1 << 6)
        /// Live scan: ignored while the scan ran, so its contents were never read.
        static let skipped = Flags(rawValue: 1 << 7)
    }

    /// For the root node this is the full path; for every other node it is the file name.
    var name: String
    let kind: Kind
    var flags: Flags
    /// Live scan: subdirectories not yet fully read. Declared here so it fits in padding.
    var pendingSubdirs: Int32 = 0
    /// Raw allocated size on disk (sum of descendants for directories).
    var size: Int64
    /// Online-only (cloud placeholder) content. A file: its full size, if it's online-only and
    /// so takes no space on disk (0 otherwise). A directory: the full size of the online-only
    /// files shown inside it (computed with the filters). See `FilterOptions.fullSizeOnlineOnly`.
    var onlineSize: Int64 = 0
    /// Size after ignore filters are applied.
    var displaySize: Int64
    /// Number of regular files in this subtree (1 for a file).
    var fileCount: Int
    /// Files shown after ignore filters are applied (Size By: Number of Files).
    var displayCount: Int
    /// Modification date, seconds since 1970.
    var modified: TimeInterval
    unowned(unsafe) var parent: FileNode?
    /// Sorted by `displaySize`, largest first, after filters are applied.
    var children: [FileNode] = []

    init(name: String, kind: Kind, flags: Flags = [], size: Int64 = 0, modified: TimeInterval = 0) {
        self.name = name
        self.kind = kind
        self.flags = flags
        self.size = size
        self.displaySize = size
        self.fileCount = kind == .file ? 1 : 0
        self.displayCount = self.fileCount
        self.modified = modified
    }

    var isDirectory: Bool { kind == .directory }
    var isRoot: Bool { parent == nil }

    var path: String {
        guard let parent else { return name }
        let p = parent.path
        return p == "/" ? "/" + name : p + "/" + name
    }

    var url: URL { URL(fileURLWithPath: path, isDirectory: isDirectory) }

    var displayName: String {
        if parent == nil { return FileManager.default.displayName(atPath: name) }
        return name
    }

    var modifiedDate: Date { Date(timeIntervalSince1970: modified) }

    var root: FileNode {
        var n = self
        while let p = n.parent { n = p }
        return n
    }

    /// Free space or unaccounted space, which aren't real files.
    var isPseudo: Bool { kind == .freeSpace || kind == .unaccounted }

    /// Sort rank: real items, then unaccounted space, then free space (last, in the lower right).
    var sortRank: Int {
        switch kind {
        case .file, .directory: 0
        case .unaccounted: 1
        case .freeSpace: 2
        }
    }

    /// Display size not counting pseudo nodes (free / unaccounted space).
    /// Drawn as online-only (hatched): a file that isn't downloaded, or a package shown as a
    /// file with nothing inside downloaded.
    var isOnlineOnly: Bool { onlineSize > 0 && size == 0 }

    var usedDisplaySize: Int64 {
        var s = displaySize
        if isRoot {
            for c in children where c.isPseudo { s -= c.displaySize }
        }
        return s
    }

    /// Flags this node and its ancestors as needing their sizes recomputed.
    func markDirty() {
        var n: FileNode? = self
        while let c = n, !c.flags.contains(.dirty) {
            c.flags.insert(.dirty)
            n = c.parent
        }
    }

    /// Chain from the tree root down to (and including) this node.
    var ancestry: [FileNode] {
        var chain: [FileNode] = [self]
        var n = self
        while let p = n.parent { chain.append(p); n = p }
        return chain.reversed()
    }

    func isDescendant(of other: FileNode) -> Bool {
        var n = parent
        while let c = n {
            if c === other { return true }
            n = c.parent
        }
        return false
    }

    func isSelfOrDescendant(of other: FileNode) -> Bool { self === other || isDescendant(of: other) }

    /// Looks up a node by absolute path. Call on the root node.
    func descendant(atPath p: String) -> FileNode? {
        let base = path
        if p == base { return self }
        let prefix = base == "/" ? "/" : base + "/"
        guard p.hasPrefix(prefix) else { return nil }
        var node = self
        for comp in p.dropFirst(prefix.count).split(separator: "/") {
            guard let c = node.children.first(where: { $0.name == comp }) else { return nil }
            node = c
        }
        return node
    }

    var fileExtension: String {
        guard let dot = name.lastIndex(of: "."), dot != name.startIndex else { return "" }
        return name[name.index(after: dot)...].lowercased()
    }
}

// MARK: - Aggregation and filtering

struct FilterOptions: Equatable, Sendable {
    var hideHidden = false
    var hideRestricted = false
    var hideFreeSpace = false
    var hideUnaccounted = false
    /// Online-only files count at their full size instead of their size on disk (0).
    /// Only display sizes change: raw `size` stays what's on disk.
    var fullSizeOnlineOnly = false
    var ignoredPaths: Set<String> = []
}

extension FileNode {
    /// Recomputes raw `size` / `fileCount` for directories, `displaySize` / `.excluded` for every
    /// node, and re-sorts children largest first. Must be called on the root node.
    /// With `onlyDirty`, only directories flagged `.dirty` (and their direct children) are
    /// revisited, which keeps refreshes cheap during a live scan; the filters must not have
    /// changed since the last full pass.
    func applyFilters(_ options: FilterOptions, onlyDirty: Bool = false) {
        var ignored = Set<ObjectIdentifier>()
        for p in options.ignoredPaths {
            if let n = descendant(atPath: p), n !== self { ignored.insert(ObjectIdentifier(n)) }
        }
        recompute(options, ignored: ignored, isRoot: true, parentHidden: false, onlyDirty: onlyDirty)
    }

    private func recompute(_ o: FilterOptions, ignored: Set<ObjectIdentifier>, isRoot: Bool,
                           parentHidden: Bool, onlyDirty: Bool) {
        var excluded = false
        if !isRoot {
            if !ignored.isEmpty && ignored.contains(ObjectIdentifier(self)) { excluded = true }
            switch kind {
            case .freeSpace: if o.hideFreeSpace { excluded = true }
            case .unaccounted: if o.hideUnaccounted { excluded = true }
            case .file: if o.hideRestricted && flags.contains(.restricted) { excluded = true }
            case .directory: break
            }
            if o.hideHidden && flags.contains(.hidden) { excluded = true }
        }
        // Only the topmost excluded node carries the flag.
        if excluded { flags.insert(.excluded) } else { flags.remove(.excluded) }
        let hidden = parentHidden || excluded

        guard kind == .directory else {
            displaySize = hidden ? 0 : (o.fullSizeOnlineOnly && onlineSize > 0 ? max(size, onlineSize) : size)
            displayCount = hidden || kind != .file ? 0 : 1
            return
        }
        guard !onlyDirty || flags.contains(.dirty) else {
            // Unchanged since the last pass: raw size and display size still hold.
            if hidden { displaySize = 0; displayCount = 0; onlineSize = 0 }
            return
        }
        flags.remove(.dirty)
        // Hidden subtrees are still walked so their raw sizes stay right.
        var total: Int64 = 0
        var count = 0
        var shown: Int64 = 0
        var shownCount = 0
        var online: Int64 = 0
        for c in children {
            c.recompute(o, ignored: ignored, isRoot: false, parentHidden: hidden, onlyDirty: onlyDirty)
            if !c.isPseudo {
                total += c.size
                count += c.fileCount
                if c.displayCount > 0 || c.kind == .directory { online += c.onlineSize }
            }
            shown += c.displaySize
            shownCount += c.displayCount
        }
        size = total
        fileCount = count
        onlineSize = hidden ? 0 : online
        // Largest first, then unaccounted and free space (so they land in the lower-right corner).
        if !hidden && children.count > 1 {
            children.sort { a, b in a.sortRank != b.sortRank ? a.sortRank < b.sortRank : a.displaySize > b.displaySize }
        }
        displaySize = hidden ? 0 : shown
        displayCount = hidden ? 0 : shownCount
    }
}
