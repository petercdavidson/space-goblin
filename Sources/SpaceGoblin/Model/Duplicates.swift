import Foundation

/// Possible duplicates, found from what the scan already knows (name, size and date modified),
/// never by reading what's in the files. Files are possible duplicates when all three match.
/// Folders are when everything inside them is: the same files (by name, size and date) and
/// the same folders (by name, each again the same inside), whatever the folders themselves are
/// called. Matching folders are listed as one group, rather than every file inside them too.
///
/// This only reads the scanned tree; it never opens or touches the files.
struct DuplicateGroup: Identifiable {
    let id: Int
    let isFolder: Bool
    /// The copies, in the order they are on the map. Every one is the same size.
    let members: [FileNode]
    /// What one copy takes on disk.
    let size: Int64
    /// Files in one copy (1 for a file).
    let fileCount: Int
    /// What all but one copy take: the space it could free up if they are real duplicates.
    var extra: Int64 { size * Int64(members.count - 1) }
    var name: String { members[0].name }
}

enum Duplicates {
    /// Smallest file listed: empty files all match each other and free up nothing.
    static let minimumFileSize: Int64 = 1

    /// The possible duplicates in the scan under `root`, largest extra space first.
    static func find(in root: FileNode) -> [DuplicateGroup] {
        struct FileKey: Hashable {
            let name: String
            let size: Int64
            let modified: TimeInterval
        }
        func fileKey(_ n: FileNode) -> FileKey {
            FileKey(name: n.name, size: max(n.size, n.onlineSize), modified: n.modified)
        }
        // Hidden items are looked at too (so hiding or showing something needn't mean another
        // search); `groups(_:in:)` leaves them out.
        func shown(_ n: FileNode) -> Bool { !n.isPseudo }

        // 1. Files that match another by name, size and date. Size and date first, since
        // they're quick to compare and most files have a pair of their own; names only for
        // the files that share one.
        struct SizeDate: Hashable {
            let size: Int64
            let modified: TimeInterval
        }
        var first: [SizeDate: FileNode] = [:]
        var shared: [SizeDate: [FileNode]] = [:]
        func collect(_ n: FileNode) {
            for c in n.children where shown(c) {
                switch c.kind {
                case .file:
                    let size = max(c.size, c.onlineSize)
                    guard size >= minimumFileSize else { continue }
                    let k = SizeDate(size: size, modified: c.modified)
                    if let f = first[k] {
                        if shared[k] == nil { shared[k] = [f] }
                        shared[k]!.append(c)
                    } else {
                        first[k] = c
                    }
                case .directory: collect(c)
                default: break
                }
            }
        }
        collect(root)
        first = [:]
        var filesByKey: [FileKey: [FileNode]] = [:]
        for list in shared.values {
            for f in list { filesByKey[fileKey(f), default: []].append(f) }
        }
        var fileHash: [ObjectIdentifier: Int] = [:]
        for (k, list) in filesByKey where list.count > 1 {
            let h = k.hashValue
            for f in list { fileHash[ObjectIdentifier(f)] = h }
        }

        // 2. Folders whose every item is a possible duplicate get a fingerprint of what's
        // inside them; folders with the same fingerprint match.
        var foldersBySig: [Int: [FileNode]] = [:]
        /// The folder's fingerprint, or nil if something inside isn't a possible duplicate
        /// (or there are no files in it at all).
        @discardableResult
        func signature(_ d: FileNode) -> (sig: Int, files: Int)? {
            var parts: [Int] = []
            parts.reserveCapacity(d.children.count)
            var files = 0
            var allMatch = true
            for c in d.children where shown(c) {
                switch c.kind {
                case .file:
                    if let h = fileHash[ObjectIdentifier(c)] {
                        parts.append(h)
                        files += 1
                    } else {
                        allMatch = false
                    }
                case .directory:
                    // Look inside every folder, even once this one is known not to match, so
                    // matching folders deeper down are found.
                    if let s = signature(c) {
                        var h = Hasher()
                        h.combine(c.name)
                        h.combine(s.sig)
                        parts.append(h.finalize())
                        files += s.files
                    } else if c.children.contains(where: shown) || c.flags.contains(.unreadable) {
                        allMatch = false
                    }
                    // An empty folder doesn't stop its folder matching.
                default: break
                }
            }
            guard allMatch, files > 0, !d.flags.contains(.unreadable), !d.flags.contains(.scanning) else { return nil }
            parts.sort()
            var h = Hasher()
            h.combine(parts)
            let sig = h.finalize()
            if d !== root { foldersBySig[sig, default: []].append(d) }
            return (sig, files)
        }
        signature(root)

        // 3. Groups. A folder group's members cover everything inside them; a group is only
        // listed if it has a copy outside the folders of some bigger group.
        var folderGroups = foldersBySig.values.filter { $0.count > 1 }
        var inMatchedFolder = Set<ObjectIdentifier>()
        for g in folderGroups { for f in g { inMatchedFolder.insert(ObjectIdentifier(f)) } }
        func covered(_ n: FileNode) -> Bool {
            var p = n.parent
            while let c = p {
                if inMatchedFolder.contains(ObjectIdentifier(c)) { return true }
                p = c.parent
            }
            return false
        }
        folderGroups = folderGroups.filter { !$0.allSatisfy(covered) }
        let fileGroups = filesByKey.values.filter { $0.count > 1 && !$0.allSatisfy(covered) }

        var groups: [DuplicateGroup] = []
        func add(_ members: [FileNode], folder: Bool) {
            // In map order (not sorted by path: working out paths takes too long on a big scan).
            let sorted = members
            let size = sorted.map(\.size).max() ?? 0
            groups.append(DuplicateGroup(id: groups.count, isFolder: folder, members: sorted, size: size,
                                         fileCount: folder ? sorted[0].fileCount : 1))
        }
        for g in folderGroups { add(g, folder: true) }
        for g in fileGroups { add(g, folder: false) }
        groups.sort { a, b in
            a.extra != b.extra ? a.extra > b.extra : a.name < b.name
        }
        return groups.enumerated().map { i, g in
            DuplicateGroup(id: i, isFolder: g.isFolder, members: g.members, size: g.size, fileCount: g.fileCount)
        }
    }

    /// The groups with at least two copies inside `folder` that aren't hidden (left off the
    /// map by the Hide/Show settings), keeping only those copies.
    static func groups(_ all: [DuplicateGroup], in folder: FileNode) -> [DuplicateGroup] {
        func visible(_ n: FileNode) -> Bool {
            var c: FileNode? = n
            while let x = c {
                if x.flags.contains(.excluded) { return false }
                c = x.parent
            }
            return true
        }
        return all.compactMap { g in
            let inside = g.members.filter { (folder.isRoot || $0.isDescendant(of: folder)) && visible($0) }
            guard inside.count > 1 else { return nil }
            return inside.count == g.members.count ? g
                : DuplicateGroup(id: g.id, isFolder: g.isFolder, members: inside, size: g.size, fileCount: g.fileCount)
        }
    }
}
