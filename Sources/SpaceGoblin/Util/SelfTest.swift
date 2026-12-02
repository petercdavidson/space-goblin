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
            let s = n.children.filter { !$0.isPseudo }.reduce(Int64(0)) { $0 + $1.size }
            let c = n.children.reduce(0) { $0 + $1.fileCount }
            // Largest first, free space last.
            let sorted = zip(n.children, n.children.dropFirst()).allSatisfy {
                $0.isPseudo == $1.isPseudo ? $0.displaySize >= $1.displaySize : $1.isPseudo
            }
            return s == n.size && c == n.fileCount && sorted && n.pendingSubdirs == 0
                && n.children.allSatisfy { $0.parent === n && consistent($0) }
        }
        func anyFlag(_ n: FileNode, _ f: FileNode.Flags) -> Bool {
            !n.flags.isDisjoint(with: f) || n.children.contains { anyFlag($0, f) }
        }
        func wait(_ seconds: Double) async { try? await Task.sleep(for: .seconds(seconds)) }

        Task { @MainActor in
            m.open(path: path)
            check(m.screen == .treemap && m.isScanning, "treemap shows while scanning")
            var sawPartial = false
            var finishedOrder: [ObjectIdentifier] = []
            var orderStable = true
            while m.isScanning {
                if let r = m.root, r.flags.contains(.scanning) {
                    // Finished items under a scanning folder may only be appended, never reordered.
                    let now = r.children.filter { !$0.isPseudo && !$0.flags.contains(.scanning) }.map(ObjectIdentifier.init)
                    if !now.starts(with: finishedOrder) { orderStable = false }
                    finishedOrder = now
                    if !now.isEmpty { sawPartial = true }
                }
                await wait(0.05)
            }
            check(orderStable, "finished folders keep their order while scanning")
            guard let root = m.result?.root else { print("scan failed"); exit(1) }
            print("scanned \(root.path): \(root.fileCount) files, \(root.size) bytes")
            print("  (partial tree visible during scan: \(sawPartial); live scan took \(Fmt.duration(m.result?.duration ?? 0)))")
            check(consistent(root), "tree sizes consistent after live scan")
            check(!anyFlag(root, [.scanning, .dirty]), "no folders left marked scanning or dirty")

            // The incrementally built tree must match a one-shot scan of the same folder.
            let direct = Scanner(path: path, filter: Preferences.shared.filter)
            if let d = await direct.scan() {
                check(d.root.size == root.size && d.root.fileCount == root.fileCount,
                      "live totals match a direct scan (\(d.root.size) / \(d.root.fileCount))")
            }

            // Sessions: going Home keeps results; opening again reuses them; fresh replaces them.
            let s = m.session
            m.goHome()
            m.open(path: path)
            check(m.session === s && !m.isScanning, "reopening shows kept results")
            m.open(path: path, fresh: true)
            check(m.session !== s && m.isScanning, "rescan starts a new session")
            check(ScanStore.shared.sessions.count == 1, "old session replaced")
            m.goHome()
            check(m.session?.isScanning == true, "scan keeps running after going Home")
            while m.isScanning { await wait(0.05) }
            m.open(path: path)
            guard let root = m.root, m.result != nil else { print("rescan failed"); exit(1) }
            check(consistent(root), "background scan finished consistent")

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
            // Column layout: a newly finished item taken from the "still scanning" space leaves
            // earlier columns where they were, and the pseudo blocks stay on the right.
            let box = CGRect(x: 0, y: 0, width: 1200, height: 800)
            let before = TreemapLayout.split([50, 30, 80, 20, 5, 300, 100], pseudoFrom: 5, in: box)
            let after = TreemapLayout.split([50, 30, 80, 20, 5, 40, 260, 100], pseudoFrom: 6, in: box)
            func same(_ a: CGRect, _ b: CGRect) -> Bool { abs(a.minX - b.minX) + abs(a.minY - b.minY) + abs(a.width - b.width) + abs(a.height - b.height) < 0.01 }
            check((0..<3).allSatisfy { same(before[$0], after[$0]) }, "column layout keeps earlier items in place")
            check(after[6].maxX == box.maxX && after[7].maxX == box.maxX && after[6].minX >= after[0...5].map(\.maxX).max()!,
                  "free and scanning blocks on the right")
            let items = TreemapLayout.build(root: root, bounds: CGRect(x: 0, y: 0, width: 1200, height: 800))
            check(!items.isEmpty, "layout produces \(items.count) items")
            print(failures == 0 ? "ALL PASSED" : "\(failures) FAILED")
            exit(failures == 0 ? 0 : 1)
        }
    }
}
