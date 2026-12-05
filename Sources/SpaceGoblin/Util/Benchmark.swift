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
