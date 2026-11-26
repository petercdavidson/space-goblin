import Foundation

/// A node in the scanned file tree. Directories own their children; children point back
/// to their parent with an unowned reference (parents always outlive their children).
final class FileNode: @unchecked Sendable {
    enum Kind: UInt8 {
        case file
        case directory
        case freeSpace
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
    }

    /// For the root node this is the full path; for every other node it is the file name.
    var name: String
    let kind: Kind
    var flags: Flags
    /// Raw allocated size on disk (sum of descendants for directories).
    var size: Int64
    /// Size after ignore filters are applied.
    var displaySize: Int64
    /// Number of regular files in this subtree (1 for a file).
    var fileCount: Int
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

    /// Display size not counting a free-space pseudo node.
    var usedDisplaySize: Int64 {
        var s = displaySize
        if isRoot {
            for c in children where c.kind == .freeSpace && !c.flags.contains(.excluded) { s -= c.displaySize }
        }
        return s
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
    var ignoredPaths: Set<String> = []
}

extension FileNode {
    /// Computes raw `size` and `fileCount` for directories from their children.
    @discardableResult
    func aggregate() -> (Int64, Int) {
        guard kind == .directory else { return (size, kind == .file ? 1 : 0) }
        var total: Int64 = 0
        var count = 0
        for c in children {
            let (s, n) = c.aggregate()
            total += s
            count += n
        }
        size = total
        fileCount = count
        return (total, count)
    }

    /// Recomputes `displaySize` / `.excluded` for the whole tree and re-sorts children.
    /// Must be called on the root node.
    func applyFilters(_ options: FilterOptions) {
        var ignored = Set<ObjectIdentifier>()
        for p in options.ignoredPaths {
            if let n = descendant(atPath: p), n !== self { ignored.insert(ObjectIdentifier(n)) }
        }
        _ = recompute(options, ignored: ignored, isRoot: true)
    }

    private func recompute(_ o: FilterOptions, ignored: Set<ObjectIdentifier>, isRoot: Bool) -> Int64 {
        var excluded = false
        if !isRoot {
            if !ignored.isEmpty && ignored.contains(ObjectIdentifier(self)) { excluded = true }
            switch kind {
            case .freeSpace: if o.hideFreeSpace { excluded = true }
            case .file: if o.hideRestricted && flags.contains(.restricted) { excluded = true }
            case .directory: break
            }
            if o.hideHidden && flags.contains(.hidden) { excluded = true }
        }
        if excluded {
            flags.insert(.excluded)
            displaySize = 0
            return 0
        }
        flags.remove(.excluded)
        if kind == .directory {
            var total: Int64 = 0
            for c in children { total += c.recompute(o, ignored: ignored, isRoot: false) }
            if children.count > 1 { children.sort { $0.displaySize > $1.displaySize } }
            displaySize = total
        } else {
            displaySize = size
        }
        return displaySize
    }
}
