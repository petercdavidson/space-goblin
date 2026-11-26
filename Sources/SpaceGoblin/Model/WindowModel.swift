import AppKit
import Observation
import SwiftUI

struct HoverState {
    let item: TreemapItem
    let point: CGPoint
}

struct Toast: Equatable {
    let id = UUID()
    let message: String
    let systemImage: String
    let busy: Bool
}

/// State for one window: home screen, scanning, or the treemap of a finished scan.
@Observable @MainActor
final class WindowModel {
    enum Screen { case home, scanning, treemap }

    var screen: Screen = .home
    var progress = ScanProgress()
    var scanTarget: String?
    var scanStart = Date()
    var scanEstimate: Int64?
    var result: ScanResult?
    var focus: FileNode?
    var selection: FileNode?
    var hover: HoverState?
    var treeVersion = 0
    var toast: Toast?

    @ObservationIgnored private var scanner: Scanner?
    @ObservationIgnored private var progressTimer: Timer?
    @ObservationIgnored private var toastTask: Task<Void, Never>?
    @ObservationIgnored weak var treemapView: TreemapNSView?
    @ObservationIgnored private var legendCache: (key: ObjectIdentifier, version: Int, value: [(FileCategory, Int64)])?

    private var prefs: Preferences { .shared }

    var title: String {
        switch screen {
        case .home: "Space Goblin"
        case .scanning: "Scanning " + (scanTarget.map { FileManager.default.displayName(atPath: $0) } ?? "")
        case .treemap: focus?.displayName ?? "Space Goblin"
        }
    }

    // MARK: - Scanning

    func chooseFolderToScan() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Scan"
        panel.message = "Choose a disk or folder to scan"
        panel.begin { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            Task { @MainActor in self?.startScan(path: url.path) }
        }
    }

    func startScan(path rawPath: String, restoreFocusPath: String? = nil) {
        scanner?.cancel()
        let path = (rawPath as NSString).resolvingSymlinksInPath
        let scanner = Scanner(path: path, filter: prefs.filter)
        self.scanner = scanner
        scanTarget = scanner.rootPath
        scanStart = Date()
        scanEstimate = scanner.estimatedTotal
        progress = ScanProgress()
        hover = nil
        screen = .scanning

        progressTimer?.invalidate()
        progressTimer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let s = self.scanner else { return }
                self.progress = s.snapshot
            }
        }

        Task { [weak self] in
            let r = await scanner.scan()
            guard let self, self.scanner === scanner else { return }
            self.progressTimer?.invalidate()
            self.progressTimer = nil
            self.scanner = nil
            if let r {
                self.finishScan(r, restoreFocusPath: restoreFocusPath)
            } else if !scanner.isCancelled {
                self.screen = self.result == nil ? .home : .treemap
                self.showAlert("Couldn’t scan “\(Fmt.abbreviate(path))”", "The folder may no longer exist or you may not have permission to read it.")
            }
        }
    }

    func cancelScan() {
        scanner?.cancel()
        scanner = nil
        progressTimer?.invalidate()
        progressTimer = nil
        screen = result == nil ? .home : .treemap
    }

    private func finishScan(_ r: ScanResult, restoreFocusPath: String?) {
        if r.appliedFilter != prefs.filter { r.root.applyFilters(prefs.filter) }
        result = r
        focus = restoreFocusPath.flatMap { r.root.descendant(atPath: $0) } ?? r.root
        selection = nil
        hover = nil
        treeVersion += 1
        screen = .treemap
        RecentsStore.shared.record(path: r.rootPath, size: r.root.size, fileCount: r.root.fileCount, date: r.date)
    }

    func openRecent(_ path: String) {
        if let r = result, r.rootPath == path {
            showTreemap()
        } else {
            startScan(path: path)
        }
    }

    func showTreemap() {
        guard result != nil else { return }
        screen = .treemap
    }

    func goHome() {
        if screen == .scanning { cancelScan() }
        hover = nil
        screen = .home
    }

    func rescanAll() {
        guard let r = result else { return }
        startScan(path: r.rootPath, restoreFocusPath: focus?.path)
    }

    // MARK: - Navigation

    var canZoomOut: Bool { screen == .treemap && focus?.parent != nil }

    func zoom(into node: FileNode) {
        guard node.isDirectory, node !== focus else { return }
        focus = node
        selection = nil
        hover = nil
    }

    func zoomIntoSelection() {
        if let s = selection, s.isDirectory { zoom(into: s) }
    }

    func zoomOut() {
        guard let f = focus, let p = f.parent else { return }
        focus = p
        selection = f
        hover = nil
    }

    func navigate(to node: FileNode) {
        guard node !== focus else { return }
        let old = focus
        focus = node
        selection = old.flatMap { o in o.isDescendant(of: node) ? o.ancestry.first { $0.parent === node } : nil }
        hover = nil
    }

    // MARK: - Filters

    func applyFilters() {
        guard let r = result else { return }
        r.root.applyFilters(prefs.filter)
        // Make sure we're not looking at something that just got hidden.
        // Only the topmost excluded node carries the flag, so check the whole ancestry.
        if let f = focus, let hidden = f.ancestry.first(where: { $0.flags.contains(.excluded) }) {
            focus = hidden.parent ?? r.root
        }
        if let s = selection, s.ancestry.contains(where: { $0.flags.contains(.excluded) }) { selection = nil }
        hover = nil
        treeVersion += 1
    }

    // MARK: - Actions

    func perform(_ action: TreemapAction, on node: FileNode) {
        switch action {
        case .quickLook:
            selection = node
            treemapView?.toggleQuickLook(forceOpen: true)
        case .reveal: NSWorkspace.shared.activateFileViewerSelecting([node.url])
        case .open: NSWorkspace.shared.open(node.url)
        case .zoomIn: zoom(into: node)
        case .rescan: rescan(node)
        case .ignore: ignore(node)
        case .compress: compress(node)
        case .copyPath:
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(node.path, forType: .string)
            showToast("Copied path", systemImage: "doc.on.doc")
        case .trash: confirmTrash(node)
        }
    }

    func performOnSelection(_ action: TreemapAction) {
        guard let node = selection ?? focus else { return }
        perform(action, on: node)
    }

    func ignore(_ node: FileNode) {
        guard !node.isRoot else { return }
        prefs.ignore(node.path)
        showToast("Ignoring “\(node.displayName)”", systemImage: "eye.slash")
    }

    func rescan(_ node: FileNode) {
        if node.isRoot { rescanAll(); return }
        let path = node.path
        showToast("Rescanning “\(node.displayName)”…", systemImage: "arrow.clockwise", busy: true)
        let scanner = Scanner(path: path, filter: FilterOptions())
        Task { [weak self] in
            let r = await scanner.scan()
            guard let self else { return }
            guard let r, let current = self.result?.root.descendant(atPath: path), let parent = current.parent else {
                self.showToast("Couldn’t rescan “\((path as NSString).lastPathComponent)”", systemImage: "exclamationmark.triangle")
                return
            }
            self.replace(current, in: parent, with: r.root)
            self.showToast("Rescanned “\(current.name)”", systemImage: "checkmark.circle")
        }
    }

    private func replace(_ old: FileNode, in parent: FileNode, with new: FileNode) {
        let focusPath = focus?.path
        new.name = old.name
        new.flags = old.flags.subtracting(.excluded).union(new.flags.intersection([.unreadable]))
        new.parent = parent
        // A free-space node is only ever attached to volume roots, never here.
        new.children.removeAll { $0.kind == .freeSpace }
        if let i = parent.children.firstIndex(where: { $0 === old }) {
            parent.children[i] = new
        }
        adjust(from: parent, size: new.size - old.size, files: new.fileCount - old.fileCount)
        if let fp = focusPath, focus?.isSelfOrDescendant(of: old) == true {
            focus = result?.root.descendant(atPath: fp) ?? new
        }
        if selection?.isSelfOrDescendant(of: old) == true { selection = nil }
        applyFilters()
    }

    private func adjust(from node: FileNode?, size: Int64, files: Int) {
        var n = node
        while let c = n {
            c.size += size
            c.fileCount += files
            n = c.parent
        }
    }

    private func remove(_ node: FileNode) {
        guard let parent = node.parent else { return }
        parent.children.removeAll { $0 === node }
        adjust(from: parent, size: -node.size, files: -node.fileCount)
        if let f = focus, f.isSelfOrDescendant(of: node) { focus = parent }
        if let s = selection, s.isSelfOrDescendant(of: node) { selection = nil }
        applyFilters()
    }

    private func confirmTrash(_ node: FileNode) {
        guard !node.isRoot else { return }
        let alert = NSAlert()
        alert.messageText = "Move “\(node.displayName)” to the Trash?"
        var info = "\(Fmt.size(node.size)) will be moved to the Trash."
        if node.isDirectory { info = "This folder contains \(Fmt.count(node.fileCount)) files (\(Fmt.size(node.size)))." }
        alert.informativeText = info
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Move to Trash")
        alert.addButton(withTitle: "Cancel")
        alert.icon = Icons.icon(forPath: node.path)
        let handler: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            guard response == .alertFirstButtonReturn else { return }
            Task { @MainActor in self?.trash(node) }
        }
        if let window = treemapView?.window ?? NSApp.keyWindow {
            alert.beginSheetModal(for: window, completionHandler: handler)
        } else {
            handler(alert.runModal())
        }
    }

    func trash(_ node: FileNode) {
        let url = node.url
        let name = node.displayName
        let size = node.size
        Task { [weak self] in
            let error: Error? = await Task.detached {
                do {
                    try FileManager.default.trashItem(at: url, resultingItemURL: nil)
                    return nil
                } catch {
                    return error
                }
            }.value
            guard let self else { return }
            if let error {
                self.showAlert("Couldn’t move “\(name)” to the Trash", error.localizedDescription)
            } else {
                self.remove(node)
                self.showToast("Moved “\(name)” to the Trash — freed \(Fmt.size(size))", systemImage: "trash")
            }
        }
    }

    func compress(_ node: FileNode) {
        let src = node.path
        let dir = (src as NSString).deletingLastPathComponent
        let base = (src as NSString).lastPathComponent
        var dest = (dir as NSString).appendingPathComponent(base + ".zip")
        var n = 2
        while FileManager.default.fileExists(atPath: dest) {
            dest = (dir as NSString).appendingPathComponent("\(base) \(n).zip")
            n += 1
        }
        let destination = dest
        showToast("Compressing “\(base)”…", systemImage: "archivebox", busy: true)
        Task { [weak self] in
            let status: Int32 = await Task.detached {
                let p = Process()
                p.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
                p.arguments = ["-c", "-k", "--sequesterRsrc", "--keepParent", src, destination]
                do {
                    try p.run()
                    p.waitUntilExit()
                    return p.terminationStatus
                } catch {
                    return -1
                }
            }.value
            guard let self else { return }
            guard status == 0 else {
                self.showAlert("Couldn’t compress “\(base)”", "ditto exited with status \(status).")
                return
            }
            var st = stat()
            if lstat(destination, &st) == 0, let parent = self.result?.root.descendant(atPath: dir), parent.isDirectory {
                let zip = FileNode(name: (destination as NSString).lastPathComponent, kind: .file,
                                   size: Int64(st.st_blocks) * 512, modified: TimeInterval(st.st_mtimespec.tv_sec))
                zip.parent = parent
                parent.children.append(zip)
                self.adjust(from: parent, size: zip.size, files: 1)
                self.applyFilters()
                self.showToast("Created “\(zip.name)” (\(Fmt.size(zip.size)))", systemImage: "checkmark.circle")
            } else {
                self.showToast("Created “\((destination as NSString).lastPathComponent)”", systemImage: "checkmark.circle")
            }
        }
    }

    // MARK: - Legend

    /// Total size per file category under the focus (only used in file-type color mode).
    func categoryTotals() -> [(FileCategory, Int64)] {
        guard let focus else { return [] }
        let key = ObjectIdentifier(focus)
        if let c = legendCache, c.key == key, c.version == treeVersion { return c.value }
        var totals = [Int64](repeating: 0, count: FileCategory.allCases.count)
        func walk(_ n: FileNode, _ inherited: FileCategory?) {
            if n.flags.contains(.excluded) { return }
            switch n.kind {
            case .file: totals[(inherited ?? FileCategory.of(n.fileExtension)).rawValue] += n.displaySize
            case .directory:
                let cat = inherited ?? ((n.flags.contains(.package) && n.fileExtension == "app") ? .application : nil)
                for c in n.children { walk(c, cat) }
            case .freeSpace: break
            }
        }
        walk(focus, nil)
        let value = FileCategory.allCases.map { ($0, totals[$0.rawValue]) }.filter { $0.1 > 0 }.sorted { $0.1 > $1.1 }
        legendCache = (key, treeVersion, value)
        return value
    }

    // MARK: - Feedback

    func showToast(_ message: String, systemImage: String, busy: Bool = false) {
        toastTask?.cancel()
        withAnimation(.snappy) { toast = Toast(message: message, systemImage: systemImage, busy: busy) }
        guard !busy else { return }
        toastTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut) { self?.toast = nil }
        }
    }

    func showAlert(_ title: String, _ message: String) {
        toast = nil
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        if let window = treemapView?.window ?? NSApp.keyWindow {
            alert.beginSheetModal(for: window)
        } else {
            alert.runModal()
        }
    }
}
