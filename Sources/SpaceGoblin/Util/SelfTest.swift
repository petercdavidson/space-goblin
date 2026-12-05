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
                $0.sortRank == $1.sortRank ? $0.displaySize >= $1.displaySize : $0.sortRank < $1.sortRank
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
            var blocked = true
            while m.isScanning {
                if let r = m.root, r.flags.contains(.scanning),
                   let d = r.children.first(where: { $0.isDirectory && $0.flags.contains(.scanning) }) {
                    sawPartial = true
                    // A folder still being read can't be zoomed into (its layout keeps moving).
                    m.zoom(into: d)
                    if m.focus !== r { blocked = false; m.navigate(to: r) }
                }
                await wait(0.05)
            }
            check(blocked, "no zooming into a folder that's still being read")
            guard let root = m.result?.root else { print("scan failed"); exit(1) }
            print("scanned \(root.path): \(root.fileCount) files, \(root.size) bytes")
            print("  (partial tree visible during scan: \(sawPartial); live scan took \(Fmt.duration(m.result?.duration ?? 0)))")
            check(consistent(root), "tree sizes consistent after live scan")
            check(!anyFlag(root, [.scanning, .dirty]), "no folders left marked scanning or dirty")

            // The incrementally built tree must match a one-shot scan of the same folder.
            let direct = Scanner(path: path, filter: Preferences.shared.filter(for: path))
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

            // Cancelling a running scan goes Home, even when other results are loaded.
            let other = ScanStore.normalize(path) == "/Applications" ? "/System/Library" : "/Applications"
            m.open(path: other)
            check(m.isScanning, "second scan running")
            await wait(0.3)
            m.cancelScan()
            await wait(1.0)
            check(m.screen == .home && m.session == nil, "cancel returns Home (screen: \(m.screen), session: \(m.session?.path ?? "none"))")
            check(ScanStore.shared.session(for: other) == nil, "cancelled scan discarded")
            m.open(path: path)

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
                Preferences.shared.ignore(big.path, in: m.session!.path)
                m.applyFilters()
                check(big.flags.contains(.excluded) && root.displaySize == shown - big.displaySize - 0 || root.displaySize < shown, "ignore hides item")
                Preferences.shared.unignore(big.path, in: m.session!.path)
                m.applyFilters()
                check(root.displaySize == shown, "unignore restores size")
            }

            // Ignoring a folder mid-scan stops it being read; un-ignoring it reads it after all.
            m.open(path: path, fresh: true)
            var skippedPath: String?
            while m.isScanning {
                if skippedPath == nil, let r = m.root,
                   let d = r.children.first(where: { $0.isDirectory && $0.flags.contains(.scanning) }) {
                    skippedPath = d.path
                    m.ignore(d)
                }
                await wait(0.005)
            }
            if let sp = skippedPath, let r = m.root, let d = r.descendant(atPath: sp) {
                let wasSkipped = anyFlag(d, [.skipped])
                print("  (ignored \(d.name) mid-scan; skipped before it was fully read: \(wasSkipped))")
                check(consistent(r), "consistent after ignoring mid-scan")
                Preferences.shared.unignore(sp, in: m.session!.path)
                m.applyFilters()
                if wasSkipped {
                    for _ in 0..<400 where r.descendant(atPath: sp) === d { await wait(0.05) }
                }
                // The folder is read on its own, like any Rescan, so it's compared with a scan of just
                // that folder (a whole-tree scan can count shared hard links elsewhere instead).
                if let direct = await Scanner(path: path, filter: Preferences.shared.filter(for: path)).scan(),
                   let solo = await Scanner(path: sp, filter: Preferences.shared.filter(for: path)).scan() {
                    let now = r.descendant(atPath: sp)
                    let expected = wasSkipped ? solo.root.size : (direct.root.descendant(atPath: sp)?.size ?? -1)
                    check((!wasSkipped || now !== d) && now?.size == expected && r.fileCount == direct.root.fileCount,
                          "un-ignoring a skipped folder reads it (\(now?.size ?? -1) vs \(expected))")
                }
                check(consistent(r) && !anyFlag(r, [.skipped, .scanning]), "consistent after reading the skipped folder")
            } else {
                print("  (scan finished before a folder could be ignored mid-scan)")
            }
            // Saved results come back the same (ScanArchive is off during the self-test, so this
            // only encodes and decodes in memory).
            if let r = m.result {
                // By path, since items of equal size can sort either way.
                func shape(_ root: FileNode) -> [String] {
                    var out: [String] = []
                    func walk(_ n: FileNode, _ path: String) {
                        out.append("\(path)|\(n.kind)|\(n.size)|\(n.fileCount)|\(Int(n.modified))|\(n.children.count)")
                        for c in n.children { walk(c, path + "/" + c.name) }
                    }
                    walk(root, root.name)
                    return out.sorted()
                }
                let t0 = CFAbsoluteTimeGetCurrent()
                let bytes = ScanArchive.encode(r)
                let t1 = CFAbsoluteTimeGetCurrent()
                if let l = try? ScanArchive.decode(Data(bytes)) {
                    let t2 = CFAbsoluteTimeGetCurrent()
                    let restored = ScanSession(restoring: l)
                    print(String(format: "  (archive: %.1f MB, encode %.0fms, decode %.0fms)",
                                 Double(bytes.count) / 1e6, (t1 - t0) * 1000, (t2 - t1) * 1000))
                    check(shape(restored.root) == shape(r.root) && consistent(restored.root)
                          && restored.result?.date == r.date && restored.result?.fileCount == r.fileCount,
                          "saved results restore identically")
                } else {
                    check(false, "saved results decode")
                }
                // Scans saved before 2.23 set bit 1 ("restricted"); loading drops it.
                let old = FileNode.Flags(rawValue: 1 << 1)
                if let c = r.root.children.first {
                    c.flags.insert(old)
                    let l = try? ScanArchive.decode(Data(ScanArchive.encode(r)))
                    c.flags.remove(old)
                    func anyOld(_ n: FileNode) -> Bool { n.flags.contains(old) || n.children.contains(where: anyOld) }
                    check(l != nil && !anyOld(l!.root), "old restricted bit is dropped when loading a saved scan")
                }
            }

            // Stopping keeps what was read; the saved copy comes back stopped; resuming finishes
            // it with the same totals as a full scan.
            do {
                Scanner.testEntryDelay = 300
                guard let s = ScanSession(path: path) else { print("can't scan"); exit(1) }
                s.begin()
                await wait(0.6)
                // Mid-scan, a folder that's been read in full can be zoomed into; one that's still
                // being read can't.
                let mz = WindowModel()
                mz.show(s)
                if let done = s.root.children.first(where: { $0.isDirectory && !$0.flags.contains(.scanning) && $0.fileCount > 0 }),
                   let busy = s.root.children.first(where: { $0.isDirectory && $0.flags.contains(.scanning) }) {
                    mz.zoom(into: busy)
                    let blockedBusy = mz.focus === s.root
                    mz.zoom(into: done)
                    check(blockedBusy && mz.focus === done, "mid-scan: zoom into a finished folder, not one still being read")
                    mz.navigate(to: s.root)
                } else {
                    print("  (no finished and unfinished folders side by side to test zooming)")
                }
                s.stop()
                Scanner.testEntryDelay = 0
                let partial = s.result
                check(s.isStopped && partial?.isComplete == false && s.unreadFolderCount > 0,
                      "stop keeps partial results (\(Fmt.count(partial?.fileCount ?? 0)) files, \(s.unreadFolderCount) folders unread)")
                await wait(0.5)  // the stopped workers must not change anything
                check(s.result?.fileCount == partial?.fileCount && s.isStopped, "nothing changes after stopping")
                if let r = s.result, let l = try? ScanArchive.decode(Data(ScanArchive.encode(r))) {
                    let restored = ScanSession(restoring: l)
                    check(restored.isStopped && restored.unreadFolderCount == s.unreadFolderCount
                          && restored.root.size == s.root.size, "a stopped scan is saved and restored as stopped")
                    restored.resume()
                    while restored.isScanning { await wait(0.05) }
                    check(restored.result?.isComplete == true && restored.root.size == root.size
                          && restored.root.fileCount == root.fileCount && consistent(restored.root),
                          "resuming a restored scan finishes it (\(restored.root.size) / \(restored.root.fileCount))")
                }
                s.resume()
                check(s.isScanning, "resume restarts the scan")
                while s.isScanning { await wait(0.05) }
                check(s.result?.isComplete == true && s.root.size == root.size && s.root.fileCount == root.fileCount
                      && consistent(s.root) && !anyFlag(s.root, [.scanning]),
                      "resumed scan matches a full scan (\(s.root.size) / \(s.root.fileCount))")
            }

            // A huge folder on a slow drive (simulated with a pause per entry): the progress line
            // counts its items as they're read, and ignoring it or cancelling stops it partway.
            let big = "/System/Library/PrivateFrameworks"
            Scanner.testEntryDelay = 3000
            do {
                let s = Scanner(path: big, filter: Preferences.shared.filter(for: big), live: true)
                let scan = Task.detached { await s.scan() }
                await wait(2.6)
                let p = s.snapshot
                // (Its items are all folders, so the file count stays 0.)
                check(p.currentPath == big && (p.currentPathItems ?? 0) > 100 && p.dirs == 0,
                      "a slow folder's items are counted while it's read (\(p.currentPathItems ?? 0) items so far)")
                let t0 = Date()
                s.skip(big)
                let r = await scan.value
                let (reads, _) = s.takeReads()
                check(r != nil && Date().timeIntervalSince(t0) < 1 && reads.count == 1 && reads[0].skipped,
                      "ignoring a folder stops its read partway (\(Fmt.duration(Date().timeIntervalSince(t0))))")
            }
            do {
                let s = Scanner(path: big, filter: Preferences.shared.filter(for: big), live: true)
                let scan = Task.detached { await s.scan() }
                await wait(1.0)
                let t0 = Date()
                s.cancel()
                let r = await scan.value
                check(r == nil && Date().timeIntervalSince(t0) < 1, "cancel stops a folder read partway")
            }
            Scanner.testEntryDelay = 0

            // Free space / still scanning go last, which squarify puts in the bottom-right corner.
            let box = CGRect(x: 0, y: 0, width: 1200, height: 800)
            let rects = TreemapLayout.squarify([300, 120, 80, 50, 20, 260, 100], in: box)
            check(abs(rects[6].maxX - box.maxX) < 0.01 && abs(rects[6].maxY - box.maxY) < 0.01, "last block in the lower-right corner")
            check(rects[0].minX == box.minX && rects[0].minY == box.minY, "largest block in the upper-left corner")
            // During a disk scan, the "Still scanning" block appears only when given the estimate
            // (WindowModel leaves it out when Ignore → Still Scanning Space is on).
            let live = FileNode(name: "/", kind: .directory, flags: [.scanning])
            let f = FileNode(name: "a", kind: .file, size: 100)
            f.parent = live
            live.children = [f]
            live.applyFilters(FilterOptions())
            let withBlock = TreemapLayout.build(root: live, bounds: box, scanEstimate: 1000)
            let without = TreemapLayout.build(root: live, bounds: box, scanEstimate: nil)
            check(withBlock.contains { $0.kind == .unscanned } && !without.contains { $0.kind == .unscanned }
                  && without.first?.rect.width ?? 0 > box.width - 10, "hiding still-scanning space gives the map the full area")
            let items = TreemapLayout.build(root: root, bounds: CGRect(x: 0, y: 0, width: 1200, height: 800))
            check(!items.isEmpty, "layout produces \(items.count) items")
            // Combine Nested Folders: top/a/b (nothing but folders) is one box, "a/b", with b's files inside.
            do {
                let top = FileNode(name: "top", kind: .directory)
                let a = FileNode(name: "a", kind: .directory), b = FileNode(name: "b", kind: .directory)
                let other = FileNode(name: "other.bin", kind: .file, size: 400)
                a.parent = top; other.parent = top; top.children = [a, other]
                b.parent = a; a.children = [b]
                var files: [FileNode] = []
                for i in 0..<3 {
                    let f = FileNode(name: "f\(i)", kind: .file, size: 200)
                    f.parent = b; files.append(f)
                }
                b.children = files
                top.applyFilters(FilterOptions())
                var style = TreemapStyle()
                style.combineChains = true
                let combined = TreemapLayout.build(root: top, bounds: box, style: style)
                let dirs = combined.filter { $0.kind == .directory }
                check(dirs.count == 1 && dirs[0].label == "a/b" && dirs[0].chainEnd === b
                      && combined.filter { $0.kind == .file && $0.node.parent === b }.count == 3,
                      "combine nested folders draws a/b as one box")
                let separate = TreemapLayout.build(root: top, bounds: box)
                check(separate.filter { $0.kind == .directory }.count == 2, "folders stay separate when combining is off")
                style = TreemapStyle()
                style.folderNameDepth = 1
                let shallow = TreemapLayout.build(root: top, bounds: box, style: style)
                let sa = shallow.first { $0.node === a }, sb = shallow.first { $0.node === b }
                check(sa?.hasHeader == true && sa?.ellipsisHeader == false && sb?.hasHeader == true && sb?.ellipsisHeader == true,
                      "folder names down to the chosen level, then a “…” strip")
                style.folderNameDepth = 0
                check(TreemapLayout.build(root: top, bounds: box, style: style).allSatisfy { !$0.ellipsisHeader },
                      "no “…” strips with folder names at all levels")
                style.folderNameDepth = -1
                check(!TreemapLayout.build(root: top, bounds: box, style: style).contains { $0.hasHeader },
                      "folder names off removes all folder name strips")

                // A Finder .DS_Store beside the only subfolder doesn't stop a two-folder chain.
                let ds = FileNode(name: ".DS_Store", kind: .file, size: 6)
                ds.parent = a; a.children = [b, ds]
                top.applyFilters(FilterOptions())
                style = TreemapStyle()
                style.combineChains = true
                check(TreemapLayout.build(root: top, bounds: box, style: style).filter { $0.kind == .directory }.map(\.label) == ["a/b"],
                      "combining ignores .DS_Store")

                // Show Packages as Files: a package is one file box, colored by its extension, and
                // ends a combined-folder chain.
                do {
                    let t = FileNode(name: "t", kind: .directory)
                    let w = FileNode(name: "w", kind: .directory)
                    let pkg = FileNode(name: "Tool.app", kind: .directory)
                    pkg.flags.insert(.package)
                    let inner = FileNode(name: "inner.bin", kind: .file, size: 300)
                    let loose = FileNode(name: "loose.txt", kind: .file, size: 300)
                    w.parent = t; loose.parent = t; t.children = [w, loose]
                    pkg.parent = w; w.children = [pkg]
                    inner.parent = pkg; pkg.children = [inner]
                    t.applyFilters(FilterOptions())
                    var ps = TreemapStyle()
                    ps.combineChains = true
                    let asFolders = TreemapLayout.build(root: t, bounds: box, style: ps)
                    check(asFolders.contains { $0.node === inner } && asFolders.first { $0.kind == .directory }?.label == "w/Tool.app",
                          "packages are folders by default")
                    ps.packagesAsFiles = true
                    let asFiles = TreemapLayout.build(root: t, bounds: box, style: ps)
                    let pi = asFiles.first { $0.node === pkg }
                    check(pi?.kind == .file && pi?.category == ps.fileTypes.category(of: "app")
                          && !asFiles.contains { $0.node === inner }
                          && asFiles.first { $0.kind == .directory }?.label == "w",
                          "show packages as files")
                }

                // Size by number of files: b's 3 files outweigh other.bin's 1 despite being smaller.
                style = TreemapStyle()
                style.sizeBy = .items
                let counted = TreemapLayout.build(root: top, bounds: box, style: style)
                let aRect = counted.first { $0.node === a }?.rect ?? .zero
                let oRect = counted.first { $0.node === other }?.rect ?? .zero
                check(top.displayCount == 5 && aRect.width * aRect.height > 2.5 * oRect.width * oRect.height,
                      "size by number of files")

                // Online-only files: no space on disk, full size only with Count Online-Only Files
                // at Full Size; raw sizes (and so scan progress) stay what's on disk.
                do {
                    let o = FileNode(name: "/", kind: .directory, flags: [.scanning])
                    let d = FileNode(name: "cloud", kind: .directory)
                    let local = FileNode(name: "local.bin", kind: .file, size: 100)
                    let remote = FileNode(name: "remote.bin", kind: .file, size: 0)
                    remote.onlineSize = 500
                    let hiddenRemote = FileNode(name: ".hidden.bin", kind: .file, flags: [.hidden], size: 0)
                    hiddenRemote.onlineSize = 50
                    d.parent = o; local.parent = o; o.children = [d, local]
                    remote.parent = d; hiddenRemote.parent = d; d.children = [remote, hiddenRemote]
                    var fo = FilterOptions(hideHidden: true)
                    o.applyFilters(fo)
                    check(o.displaySize == 100 && o.size == 100 && d.onlineSize == 500 && remote.isOnlineOnly && !local.isOnlineOnly,
                          "online-only files take no space by default")
                    fo.fullSizeOnlineOnly = true
                    o.applyFilters(fo)
                    check(o.displaySize == 600 && o.size == 100 && d.displaySize == 500 && o.children.first === d,
                          "online-only files at full size (raw size unchanged)")
                    var os = TreemapStyle()
                    os.fullSizeOnlineOnly = true
                    let block = TreemapLayout.build(root: o, bounds: box, scanEstimate: 1100, style: os)
                        .first { $0.kind == .unscanned }?.aggregateSize
                    check(block == 1000, "still-scanning space goes by disk space with full-size online-only files (\(block ?? -1))")

                    let saved = ScanResult(root: o, rootPath: "/", isVolume: false, fileCount: 3, dirCount: 2,
                                           unreadableCount: 0, unreadable: [], duration: 1, date: Date(), appliedFilter: fo)
                    let loaded = try? ScanArchive.decode(Data(ScanArchive.encode(saved)))
                    loaded?.root.applyFilters(fo)
                    check(loaded?.root.displaySize == 600 && loaded?.root.size == 100, "online-only sizes are saved with a scan")
                }

                // File types: typed extensions are cleaned up, and edits change the lookup.
                var types = FileTypes.standard
                check(FileTypes.parseExtensions("*.JPG, .png  tiff png") == ["jpg", "png", "tiff"], "extension parsing")
                types.categories[0].extensions.append("xyz")
                types.rebuildLookup()
                check(types.category(of: "xyz") == 0 && types.category(of: "nope") == FileTypes.other
                      && FileTypes.standard.category(of: "jpg") == 2, "file type lookup")
                let round = try? JSONDecoder().decode(FileTypes.self, from: JSONEncoder().encode(types))
                check(round == types && round?.category(of: "xyz") == 0, "file types save and load")
            }
            print(failures == 0 ? "ALL PASSED" : "\(failures) FAILED")
            exit(failures == 0 ? 0 : 1)
        }
    }
}
