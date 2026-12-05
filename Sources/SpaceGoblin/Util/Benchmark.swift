import AppKit
import SwiftUI

/// Command-line scan for testing the scanner and layout without the UI.
enum Benchmark {
    static func run(path: String) -> Never {
        let scanner = Scanner(path: path, filter: FilterOptions())
        let sem = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var result: ScanResult?
        Task.detached {
            result = await scanner.scan()
            sem.signal()
        }
        sem.wait()
        guard let r = result else {
            print("scan failed")
            exit(1)
        }
        print("path:        \(r.rootPath)  (volume: \(r.isVolume))")
        print("files:       \(r.fileCount)")
        print("dirs:        \(r.dirCount)")
        print("unreadable:  \(r.unreadableCount)")
        for reason in UnreadableFolder.Reason.allCases {
            let list = r.unreadable.filter { $0.reason == reason }
            if let first = list.first { print("  \(reason): \(list.count)  e.g. \(first.path)") }
        }
        print("size:        \(r.root.size) bytes (\(ByteCountFormatter.string(fromByteCount: r.root.size, countStyle: .file)))")
        print(String(format: "time:        %.2fs", r.duration))
        let t0 = Date()
        let items = TreemapLayout.build(root: r.root, bounds: CGRect(x: 0, y: 0, width: 1400, height: 900))
        print(String(format: "layout:      %d items in %.1fms", items.count, Date().timeIntervalSince(t0) * 1000))
        for c in r.root.children.prefix(8) {
            print("  \(ByteCountFormatter.string(fromByteCount: c.displaySize, countStyle: .file).padding(toLength: 10, withPad: " ", startingAt: 0)) \(c.name)")
        }
        exit(0)
    }
}

extension Benchmark {
    /// Scans a folder, then prints its possible duplicates and how long finding them took.
    static func duplicates(path: String) -> Never {
        let scanner = Scanner(path: path, filter: FilterOptions())
        let sem = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var result: ScanResult?
        Task.detached {
            result = await scanner.scan()
            sem.signal()
        }
        sem.wait()
        guard let r = result else { print("scan failed"); exit(1) }
        r.root.applyFilters(FilterOptions())
        let t0 = Date()
        let groups = Duplicates.find(in: r.root)
        print(String(format: "%d files scanned, %d groups found in %.0f ms", r.fileCount, groups.count,
                     Date().timeIntervalSince(t0) * 1000))
        for g in groups.prefix(40) {
            print("\(g.isFolder ? "folder" : "file  ") \(g.name)  ×\(g.members.count)  extra \(g.extra)")
            for m in g.members { print("    \(m.path)") }
        }
        exit(0)
    }
}

/// `SpaceGoblin --snapshot <folder> <out.png> [--scanning]`: renders the treemap of a folder to a
/// PNG offscreen (as it looks mid-scan with `--scanning`), for checking visuals without the UI.
/// `--snapshot-strip <folder> <out.png> <width>` renders the live-scan progress strip instead.
/// Writes only the PNG you name; never touches the scanned folder.
@MainActor
enum Snapshot {
    static func strip(path: String, out: String, width: CGFloat) -> Never {
        guard let session = ScanSession(path: path) else { print("can't read \(path)"); exit(1) }
        let view = ScanProgressBar(model: WindowModel(), session: session)
            .frame(width: width)
            .environment(\.colorScheme, .dark)
            .background(Color(white: 0.16))
        let r = ImageRenderer(content: view)
        r.scale = 2
        guard let img = r.nsImage, let tiff = img.tiffRepresentation,
              let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) else { exit(1) }
        do { try png.write(to: URL(fileURLWithPath: out)) } catch { print(error); exit(1) }
        print("wrote \(out)")
        exit(0)
    }

    /// `SpaceGoblin --morph-bench <folder>`: how many pieces the hide/show animation cuts the map
    /// (1400×900 pt, 2x) into, and how long the new layout plus setting up the animation takes,
    /// when one deep box is hidden and shown again, and when hidden files are.
    /// Reads the folder only; prints numbers, no names.
    static func morphBench(path: String) -> Never {
        let scanner = Scanner(path: path, filter: FilterOptions())
        let sem = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var result: ScanResult?
        Task.detached {
            result = await scanner.scan()
            sem.signal()
        }
        sem.wait()
        guard let r = result else { print("scan failed"); exit(1) }
        let view = TreemapNSView(frame: CGRect(x: 0, y: 0, width: 1400, height: 900))
        var version = 1
        func show(_ f: FilterOptions, _ label: String) {
            r.root.applyFilters(f)
            version += 1
            let t0 = CACurrentMediaTime()
            view.update(root: r.root, version: version, selection: nil, colorMode: .folder,
                        animationFactor: 1, scanning: false, scanEstimate: nil, style: Preferences.shared.style)
            let setup = CACurrentMediaTime() - t0
            guard let pieces = view.debugMorphPieces else { print("\(label): no animation"); return }
            print(String(format: "%@: %d pieces, set up in %.1fms", label, pieces, setup * 1000))
        }
        view.update(root: r.root, version: version, selection: nil, colorMode: .folder, animationFactor: 1,
                    scanning: false, scanEstimate: nil, style: Preferences.shared.style)
        let items = view.debugItems
        print("\(items.count) boxes, \(items.map(\.depth).max() ?? 0) levels deep")
        // A box well down the map, big enough to see.
        for want in [5, 3, 2] {
            if let deep = items.filter({ $0.depth >= want && ($0.kind == .directory || $0.kind == .file) })
                .max(by: { $0.rect.width * $0.rect.height < $1.rect.width * $1.rect.height }) {
                var f = FilterOptions()
                f.ignoredPaths = [deep.node.path]
                show(f, "hide a box \(deep.depth) levels down")
                show(FilterOptions(), "show it again")
                break
            }
        }
        var hidden = FilterOptions()
        hidden.hideHidden = true
        show(hidden, "hide hidden files")
        show(FilterOptions(), "show hidden files")
        exit(0)
    }

    static func run(path: String, out: String, scanning: Bool) -> Never {
        let scanner = Scanner(path: path, filter: Preferences.shared.filter(for: path))
        let sem = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var result: ScanResult?
        Task.detached {
            result = await scanner.scan()
            sem.signal()
        }
        sem.wait()
        guard let r = result else { print("scan failed"); exit(1) }
        let view = TreemapNSView(frame: CGRect(x: 0, y: 0, width: 1200, height: 760))
        view.update(root: r.root, version: 1, selection: nil, colorMode: Preferences.shared.colorMode,
                    animationFactor: 0, scanning: scanning, scanEstimate: nil, style: Preferences.shared.style)
        guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { exit(1) }
        view.cacheDisplay(in: view.bounds, to: rep)
        guard let png = rep.representation(using: .png, properties: [:]) else { exit(1) }
        do { try png.write(to: URL(fileURLWithPath: out)) } catch { print(error); exit(1) }
        print("wrote \(out)")
        exit(0)
    }
}
