import AppKit

/// `SpaceGoblin --selftest <folder>`: exercises zoom, rescan, ignore and layout on a folder
/// and checks size invariants. Read-only: it never touches anything on disk.
@MainActor
enum SelfTest {
    static func run(path: String) {
        let m = WindowModel()
        var failures = 0
        func check(_ ok: Bool, _ what: String) {
            print((ok ? "  ✓ " : "  ✗ ") + what)
            if !ok { failures += 1 }
        }
        func consistent(_ n: FileNode) -> Bool {
            guard n.isDirectory else { return true }
            let s = n.children.filter { $0.kind != .freeSpace }.reduce(Int64(0)) { $0 + $1.size }
            let c = n.children.reduce(0) { $0 + $1.fileCount }
            return s == n.size && c == n.fileCount && n.children.allSatisfy { $0.parent === n && consistent($0) }
        }
        func wait(_ seconds: Double) async { try? await Task.sleep(for: .seconds(seconds)) }

        Task { @MainActor in
            m.startScan(path: path)
            while m.screen == .scanning { await wait(0.05) }
            guard let root = m.result?.root else { print("scan failed"); exit(1) }
            print("scanned \(root.path): \(root.fileCount) files, \(root.size) bytes")
            check(consistent(root), "tree sizes consistent after scan")

            let dirs = root.children.filter(\.isDirectory)
            if let d = dirs.first {
                m.zoom(into: d); check(m.focus === d, "zoom in")
                m.zoomOut(); check(m.focus === root && m.selection === d, "zoom out selects previous")
            }

            // Rescanning an unchanged subfolder should leave the tree as it was.
            if let d = dirs.first(where: { $0.name == "Projects" }) ?? dirs.first {
                let path = d.path
                let (size, files) = (root.size, root.fileCount)
                m.rescan(d)
                for _ in 0..<100 where root.descendant(atPath: path) === d { await wait(0.1) }
                check(root.descendant(atPath: path) !== d, "rescan replaces node")
                check(root.size == size && root.fileCount == files, "rescan keeps totals")
                check(consistent(root), "consistent after rescan")
            }

            // Ignore + filters.
            if let big = root.children.first(where: { $0.kind != .freeSpace }) {
                let shown = root.displaySize
                Preferences.shared.ignore(big.path)
                m.applyFilters()
                check(big.flags.contains(.excluded) && root.displaySize == shown - big.displaySize - 0 || root.displaySize < shown, "ignore hides item")
                Preferences.shared.unignore(big.path)
                m.applyFilters()
                check(root.displaySize == shown, "unignore restores size")
            }
            let items = TreemapLayout.build(root: root, bounds: CGRect(x: 0, y: 0, width: 1200, height: 800))
            check(!items.isEmpty, "layout produces \(items.count) items")
            print(failures == 0 ? "ALL PASSED" : "\(failures) FAILED")
            exit(failures == 0 ? 0 : 1)
        }
    }
}
