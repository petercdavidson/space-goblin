import CryptoKit
import Foundation

/// Finished (or stopped) scans saved in Space Goblin's own Caches folder, so their results are still there
/// after a quit, for `ScanArchive.lifetime`. Nothing outside that folder is ever written.
///
/// Format (LZFSE-compressed): a header, then the tree depth-first. Each node is its kind, flags,
/// name, size, modification time, (files, version 3+) online-only size and (directories) child
/// count. Directory sizes, file counts and
/// filtering are recomputed on load. A stopped scan keeps the `.scanning` flag on the folders it
/// hadn't finished reading, so it can be resumed.
enum ScanArchive {
    /// Kept until closed or rescanned (2.13; it used to be 24 hours). The Home screen shows the age
    /// in orange after a day and red after a week instead.
    static let lifetime: TimeInterval = .infinity

    private static let magic: UInt32 = 0x5347_5343  // "SGSC"
    /// 2 added the "complete" byte (version 1 files are read as complete).
    /// 3 added files' online-only size (older files are read as having none).
    private static let formatVersion: UInt8 = 3

    /// Off for the developer flags (--selftest, --bench, --duplicates, --snapshot), so they start clean and
    /// leave the saved scans alone.
    static let enabled: Bool = {
        let args = CommandLine.arguments
        return !["--selftest", "--bench", "--duplicates", "--snapshot", "--snapshot-strip"].contains { args.contains($0) }
    }()

    static var directory: URL {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        return caches.appendingPathComponent(Bundle.main.bundleIdentifier ?? "local.spacegoblin.SpaceGoblin", isDirectory: true)
            .appendingPathComponent("Scans", isDirectory: true)
    }

    static func fileURL(for path: String) -> URL {
        let hash = SHA256.hash(data: Data(path.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
        return directory.appendingPathComponent(hash + ".sgscan")
    }

    struct Loaded: @unchecked Sendable {
        let path: String
        let root: FileNode
        let isVolume: Bool
        let fileCount: Int
        let dirCount: Int
        let unreadableCount: Int
        let unreadable: [UnreadableFolder]
        let duration: TimeInterval
        let date: Date
        let isComplete: Bool
    }

    // MARK: Saving

    /// Encodes the result on the calling (main) thread, then compresses and writes it in the
    /// background (or right away with `wait`, when the app is quitting).
    @MainActor
    static func save(_ r: ScanResult, wait: Bool = false) {
        guard enabled else { return }
        let bytes = encode(r)
        let url = fileURL(for: r.rootPath)
        let write = {
            do {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                let data = try (Data(bytes) as NSData).compressed(using: .lzfse) as Data
                try data.write(to: url, options: .atomic)
            } catch {
                NSLog("Space Goblin: couldn’t save scan of %@: %@", r.rootPath, error.localizedDescription)
            }
        }
        if wait { write() } else { DispatchQueue.global(qos: .utility).async(execute: write) }
    }

    /// The uncompressed archive. Must run where nothing is changing the tree (the main thread).
    @MainActor
    static func encode(_ r: ScanResult) -> [UInt8] {
        var w = Writer()
        w.u32(magic)
        w.u8(formatVersion)
        w.string(r.rootPath)
        w.u8(r.isVolume ? 1 : 0)
        w.uint(r.fileCount)
        w.uint(r.dirCount)
        w.uint(r.unreadableCount)
        w.uint(r.unreadable.count)
        for u in r.unreadable {
            w.string(u.path)
            w.u8(UInt8(u.reason.rawValue))
        }
        w.f64(r.duration)
        w.f64(r.date.timeIntervalSinceReferenceDate)
        w.u8(r.isComplete ? 1 : 0)
        encode(r.root, partial: !r.isComplete, into: &w)
        return w.bytes
    }

    static func delete(path: String) {
        guard enabled else { return }
        try? FileManager.default.removeItem(at: fileURL(for: path))
    }

    private static func encode(_ n: FileNode, partial: Bool, into w: inout Writer) {
        w.u8(n.kind.rawValue)
        w.u8(n.flags.subtracting(partial ? [.excluded, .dirty] : [.excluded, .dirty, .scanning]).rawValue)
        w.string(n.name)
        w.uint(Int(max(0, n.size)))
        w.int(Int64(n.modified))
        if n.kind != .directory { w.uint(Int(max(0, n.onlineSize))) }
        if n.kind == .directory {
            w.uint(n.children.count)
            for c in n.children { encode(c, partial: partial, into: &w) }
        }
    }

    // MARK: Loading

    /// Saved scans younger than `lifetime`, newest first. Expired or unreadable ones are deleted.
    /// Slow for big scans: call off the main thread.
    static func loadAll() -> [Loaded] {
        guard enabled else { return [] }
        let fm = FileManager.default
        guard let urls = try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.contentModificationDateKey]) else { return [] }
        var out: [Loaded] = []
        for url in urls where url.pathExtension == "sgscan" {
            let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            guard Date().timeIntervalSince(modified) < lifetime,
                  let l = try? load(url), Date().timeIntervalSince(l.date) < lifetime else {
                try? fm.removeItem(at: url)
                continue
            }
            out.append(l)
        }
        return out.sorted { $0.date > $1.date }
    }

    static func load(_ url: URL) throws -> Loaded {
        let data = try (Data(contentsOf: url) as NSData).decompressed(using: .lzfse) as Data
        return try decode(data)
    }

    static func decode(_ data: Data) throws -> Loaded {
        try data.withUnsafeBytes { raw in
            var r = Reader(bytes: raw.bindMemory(to: UInt8.self))
            guard try r.u32() == magic else { throw Reader.Failure() }
            let version = try r.u8()
            guard (1...formatVersion).contains(version) else { throw Reader.Failure() }
            let path = try r.string()
            let isVolume = try r.u8() != 0
            let fileCount = try r.uint()
            let dirCount = try r.uint()
            let unreadableCount = try r.uint()
            var unreadable: [UnreadableFolder] = []
            for _ in 0..<min(try r.uint(), 100_000) {
                let p = try r.string()
                unreadable.append(UnreadableFolder(path: p, reason: .init(rawValue: Int(try r.u8())) ?? .other))
            }
            let duration = try r.f64()
            let date = Date(timeIntervalSinceReferenceDate: try r.f64())
            let isComplete = version == 1 ? true : try r.u8() != 0
            let root = try decodeNode(&r, parent: nil, version: version)
            guard root.name == path else { throw Reader.Failure() }
            return Loaded(path: path, root: root, isVolume: isVolume, fileCount: fileCount, dirCount: dirCount,
                          unreadableCount: unreadableCount, unreadable: unreadable, duration: duration, date: date,
                          isComplete: isComplete)
        }
    }

    private static func decodeNode(_ r: inout Reader, parent: FileNode?, version: UInt8) throws -> FileNode {
        guard let kind = FileNode.Kind(rawValue: try r.u8()) else { throw Reader.Failure() }
        // Bit 1 was the "restricted" flag before 2.23: drop it so it can be reused.
        let flags = FileNode.Flags(rawValue: try r.u8() & ~(1 << 1))
        let name = try r.string()
        let size = Int64(try r.uint())
        let modified = TimeInterval(try r.int())
        let n = FileNode(name: name, kind: kind, flags: flags, size: size, modified: modified)
        if version >= 3 && kind != .directory { n.onlineSize = Int64(try r.uint()) }
        n.parent = parent
        if kind == .directory {
            let count = try r.uint()
            guard count <= r.remaining else { throw Reader.Failure() }  // each child takes bytes
            n.children.reserveCapacity(count)
            for _ in 0..<count { n.children.append(try decodeNode(&r, parent: n, version: version)) }
        }
        return n
    }

    // MARK: Byte helpers

    private struct Writer {
        var bytes: [UInt8] = []
        init() { bytes.reserveCapacity(1 << 20) }
        mutating func u8(_ v: UInt8) { bytes.append(v) }
        mutating func u32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { bytes.append(contentsOf: $0) } }
        mutating func f64(_ v: Double) { withUnsafeBytes(of: v.bitPattern.littleEndian) { bytes.append(contentsOf: $0) } }
        mutating func varint(_ v: UInt64) {
            var v = v
            while v >= 0x80 { bytes.append(UInt8(truncatingIfNeeded: v) | 0x80); v >>= 7 }
            bytes.append(UInt8(v))
        }
        mutating func uint(_ v: Int) { varint(UInt64(max(0, v))) }
        /// Zigzag, so small negative numbers stay short.
        mutating func int(_ v: Int64) { varint(UInt64(bitPattern: (v << 1) ^ (v >> 63))) }
        mutating func string(_ s: String) {
            var s = s
            s.withUTF8 { u in
                varint(UInt64(u.count))
                bytes.append(contentsOf: u)
            }
        }
    }

    private struct Reader {
        struct Failure: Error {}
        let bytes: UnsafeBufferPointer<UInt8>
        var i = 0
        var remaining: Int { bytes.count - i }

        mutating func u8() throws -> UInt8 {
            guard i < bytes.count else { throw Failure() }
            defer { i += 1 }
            return bytes[i]
        }
        mutating func fixed<T: FixedWidthInteger>(_: T.Type) throws -> T {
            let n = MemoryLayout<T>.size
            guard remaining >= n else { throw Failure() }
            var v: T = 0
            for k in 0..<n { v |= T(bytes[i + k]) << (8 * k) }
            i += n
            return v
        }
        mutating func u32() throws -> UInt32 { try fixed(UInt32.self) }
        mutating func f64() throws -> Double { Double(bitPattern: try fixed(UInt64.self)) }
        mutating func varint() throws -> UInt64 {
            var v: UInt64 = 0
            var shift: UInt64 = 0
            while true {
                let b = try u8()
                guard shift < 64 else { throw Failure() }
                v |= UInt64(b & 0x7f) << shift
                if b < 0x80 { return v }
                shift += 7
            }
        }
        mutating func uint() throws -> Int {
            let v = try varint()
            guard v <= UInt64(Int.max) else { throw Failure() }
            return Int(v)
        }
        mutating func int() throws -> Int64 {
            let v = try varint()
            return Int64(bitPattern: v >> 1) ^ -Int64(bitPattern: v & 1)
        }
        mutating func string() throws -> String {
            let n = try uint()
            guard remaining >= n else { throw Failure() }
            defer { i += n }
            return String(decoding: UnsafeBufferPointer<UInt8>(rebasing: bytes[i..<i + n]), as: UTF8.self)
        }
    }
}
