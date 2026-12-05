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

/// State for one window: the home screen, or the treemap of one scan session (live or finished).
/// Sessions live in `ScanStore` and keep running / stay loaded when the window goes Home.
@Observable @MainActor
final class WindowModel {
    enum Screen { case home, treemap }

    var screen: Screen = .home
    /// The session shown on the treemap screen (and offered again from Home).
    private(set) var session: ScanSession?
    var focus: FileNode?
    var selection: FileNode?
    var hover: HoverState?
    var toast: Toast?
    /// Color index of each top-level item on the map (and of its small-items cell), for the list.
    var mapColors: (byNode: [ObjectIdentifier: Int], others: Int?) = ([:], nil)

    @ObservationIgnored private var toastTask: Task<Void, Never>?
    @ObservationIgnored weak var treemapView: TreemapNSView?
    @ObservationIgnored private var legendCache: (key: ObjectIdentifier, version: Int, date: Date, types: FileTypes, value: [(Int, Int64)])?
    /// Where each session was zoomed to when this window last left it.
    @ObservationIgnored private var lastFocus: [UUID: String] = [:]
    /// A folder to zoom into once the running scan finishes (after a rescan or `--focus`).
    @ObservationIgnored private var pendingFocusPath: String?

    private var prefs: Preferences { .shared }
    private var store: ScanStore { .shared }

    var result: ScanResult? { session?.result }
    var root: FileNode? { session?.root }
    var treeVersion: Int { session?.treeVersion ?? 0 }
    var isScanning: Bool { session?.isScanning == true }
    /// During a live disk scan, the bytes in use on the disk (the treemap's full size), unless
    /// the "Still scanning" block is hidden.
    var scanEstimate: Int64? { session.flatMap { $0.isPartial && !prefs.hideRules(in: $0.path).unscanned ? $0.estimate : nil } }

    var title: String {
        switch screen {
        case .home: "Space Goblin"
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
            Task { @MainActor in self?.open(path: url.path) }
        }
    }

    /// Shows the scan of `path`: its kept results or running scan if there is one, otherwise a
    /// new scan. With `fresh`, always starts a new scan, discarding any earlier results.
    func open(path: String, restoreFocusPath: String? = nil, fresh: Bool = false) {
        guard let (s, isNew) = store.open(path, fresh: fresh) else {
            showAlert("Couldn’t scan “\(Fmt.abbreviate(path))”", "The folder may no longer exist or you may not have permission to read it.")
            return
        }
        show(s, restoreFocusPath: restoreFocusPath)
        if !isNew, let r = s.result {
            showToast("Results from \(Fmt.relative(r.date)) · ⌘R to rescan", systemImage: "clock.arrow.circlepath")
        }
    }

    func show(_ s: ScanSession, restoreFocusPath: String? = nil) {
        rememberFocus()
        session = s
        s.applyCurrentFilters()  // the ignore settings may have changed while it was in the background
        defer { rescanSkipped() }
        let target = restoreFocusPath ?? lastFocus[s.id]
        // While a scan builds the map, the view stays at the top (no zooming until it's done).
        focus = s.isScanning ? s.root : (target.flatMap { s.root.descendant(atPath: $0) } ?? s.root)
        pendingFocusPath = s.isScanning ? target : nil
        selection = nil
        hover = nil
        screen = .treemap
    }

    private func rememberFocus() {
        if let s = session, let f = focus { lastFocus[s.id] = f.path }
    }

    /// Stops the running scan shown in this window and discards it.
    func cancelScan() {
        guard let s = session else { return }
        close(s)
    }

    /// Stops the running scan but keeps what it has read (it can be resumed).
    func stopScan() {
        guard let s = session, s.isScanning else { return }
        s.stop()
        showToast("Scan stopped · Resume it any time from the Home screen", systemImage: "pause.circle")
    }

    func resumeScan() {
        guard let s = session, s.isStopped else { return }
        s.resume()
    }

    /// Skip This Folder (see `ScanSession.skipFolder`).
    func skipFolder(_ path: String) {
        session?.skipFolder(path)
        showToast("Skipping “\((path as NSString).lastPathComponent)”", systemImage: "forward")
    }

    /// Forgets a session's results (stopping it if it's still scanning).
    func close(_ s: ScanSession) {
        store.close(s)
        prefs.forgetScan(s.path)  // hidden items and hide rules belong to the scan
        lastFocus[s.id] = nil
        if session === s {
            session = nil
            focus = nil
            selection = nil
            hover = nil
            screen = .home
        }
    }

    /// Developer aid: with SG_DEMO_MORPH=<slowdown> set, once a scan finishes, hides and shows
    /// again a box deep in the map every few seconds, so the hide/show animation can be watched.
    private func startMorphDemo() {
        guard let slow = Double(ProcessInfo.processInfo.environment["SG_DEMO_MORPH"] ?? ""),
              let scan = session?.path else { return }
        let items = treemapView?.debugItems ?? []
        let maxDepth = items.map(\.depth).max() ?? 0
        guard let target = items.filter({ $0.depth == min(maxDepth, 3) && !$0.node.isRoot && ($0.kind == .directory || $0.kind == .file) })
            .max(by: { $0.rect.width * $0.rect.height < $1.rect.width * $1.rect.height })?.node.path else { return }
        Timer.scheduledTimer(withTimeInterval: max(2, 1.2 * slow), repeats: true) { _ in
            MainActor.assumeIsolated {
                let p = Preferences.shared
                if p.hiddenPaths(in: scan).contains(target) { p.unignore(target, in: scan) } else { p.ignore(target, in: scan) }
            }
        }
    }

    /// Called when the shown session's scan finishes.
    func sessionDidFinish() {
        startMorphDemo()
        rescanSkipped()
        guard let s = session, let p = pendingFocusPath else { return }
        pendingFocusPath = nil
        if focus === s.root, let n = s.root.descendant(atPath: p) { focus = n }
    }

    func goHome() {
        rememberFocus()
        hover = nil
        screen = .home
    }

    func rescanAll() {
        guard let s = session else { return }
        open(path: s.path, restoreFocusPath: focus?.path, fresh: true)
    }

    /// The Rescan button and ⌘R: the folder being looked at, staying there (or the whole
    /// location from the top, or while a scan runs, which restarts it).
    func rescanCurrent() {
        guard let f = focus, !isScanning, !f.isRoot else { rescanAll(); return }
        rescan(f)
    }

    /// What the Rescan button rescans: nil for the whole location.
    var rescanTarget: FileNode? {
        guard let f = focus, !isScanning, !f.isRoot else { return nil }
        return f
    }

    /// Starts a separate scan of a folder inside this one, in this window. This scan's results
    /// are kept (open them again from Home).
    func newScan(of node: FileNode) {
        guard node.isDirectory, !node.isRoot else { return }
        open(path: node.path, fresh: true)
    }

    // MARK: - Navigation

    /// The map can be navigated, including during a scan. Zooming into a folder that's still
    /// being read waits until it's done, since its layout keeps shifting until then.
    var isInteractive: Bool { screen == .treemap }

    var canZoomOut: Bool { isInteractive && focus?.parent != nil }

    func zoom(into node: FileNode) {
        guard isInteractive, node.isDirectory, node !== focus,
              !isScanning || !node.flags.contains(.scanning) else { return }
        // With Combine Nested Folders, go straight to the innermost folder of a chain.
        if Preferences.shared.combineChains, let end = TreemapLayout.chainEnd(of: node, sizeBy: Preferences.shared.sizeBy,
                                                                              packagesAsFiles: Preferences.shared.packagesAsFiles),
           !isScanning || !end.flags.contains(.scanning) {
            focus = end
        } else {
            focus = node
        }
        selection = nil
        hover = nil
    }

    func zoomIntoSelection() {
        if let s = selection, s.isDirectory { zoom(into: s) }
    }

    func zoomOut() {
        guard isInteractive, let f = focus, let p = f.parent else { return }
        focus = p
        selection = f
        hover = nil
    }

    func navigate(to node: FileNode) {
        guard isInteractive, node !== focus else { return }
        let old = focus
        focus = node
        selection = old.flatMap { o in o.isDescendant(of: node) ? o.ancestry.first { $0.parent === node } : nil }
        hover = nil
    }

    // MARK: - Filters

    func applyFilters(full: Bool = false) {
        guard let session else { return }
        session.applyCurrentFilters(full: full)
        // Make sure we're not looking at something that just got hidden.
        // Only the topmost excluded node carries the flag, so check the whole ancestry.
        if let f = focus, let hidden = f.ancestry.first(where: { $0.flags.contains(.excluded) }) {
            focus = hidden.parent ?? session.root
        }
        if let s = selection, s.ancestry.contains(where: { $0.flags.contains(.excluded) }) { selection = nil }
        hover = nil
        rescanSkipped()
    }

    /// Folders ignored mid-scan weren't (fully) read. Once one is no longer ignored, the scan
    /// goes back to reading it, and when the scan is done the folder is rescanned so the parts
    /// it skipped show their real contents.
    private func rescanSkipped() {
        guard let session else { return }
        for n in session.skipRoots where !n.ancestry.contains(where: { $0.flags.contains(.excluded) }) {
            if session.isScanning {
                session.unskip(n)
            } else if session.finishSkip(n) {
                rescan(n, skippedParts: true)
            }
        }
    }

    // MARK: - Actions

    func perform(_ action: TreemapAction, on node: FileNode) {
        switch action {
        case .quickLook:
            selection = node
            treemapView?.toggleQuickLook(forceOpen: true)
        case .reveal: NSWorkspace.shared.activateFileViewerSelecting([node.url])
        case .zoomIn: zoom(into: node)
        case .rescan: rescan(node)
        case .newScan: newScan(of: node)
        case .ignore: ignore(node)
        case .skip: skipFolder(node.path)
        case .copyPath:
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(node.path, forType: .string)
            showToast("Copied path", systemImage: "doc.on.doc")
        }
    }

    func performOnSelection(_ action: TreemapAction) {
        guard isInteractive, let node = selection ?? focus else { return }
        perform(action, on: node)
    }

    /// Hides a whole kind of block in this scan (free space, unreadable & system space, or the
    /// still-scanning block), as the Hide menu's toggles do.
    func hideBlocks(_ kind: TreemapItem.Kind) {
        guard let scan = session?.path else { return }
        var r = prefs.hideRules(in: scan)
        switch kind {
        case .freeSpace: r.freeSpace = true
        case .unaccounted: r.unaccounted = true
        case .unscanned: r.unscanned = true
        default: return
        }
        prefs.setHideRules(r, in: scan)
    }

    func ignore(_ node: FileNode) {
        guard !node.isRoot, let scan = session?.path else { return }
        prefs.ignore(node.path, in: scan)
        session?.skip(node)  // mid-scan: don't bother reading it
        showToast("Hiding “\(node.displayName)” · Undo in the Hide/Show menu", systemImage: "eye.slash")
    }

    /// `skippedParts`: the folder was ignored mid-scan, so parts of it were never read.
    func rescan(_ node: FileNode, skippedParts: Bool = false) {
        if node.isRoot { rescanAll(); return }
        guard !isScanning else {
            showToast("Wait for the scan to finish to rescan a folder", systemImage: "hourglass")
            return
        }
        let path = node.path
        let session = session
        showToast("Rescanning “\(node.displayName)”…", systemImage: "arrow.clockwise", busy: true)
        let scanner = Scanner(path: path, filter: FilterOptions())
        Task { [weak self] in
            let r = await scanner.scan()
            guard let self else { return }
            // Drop the result if the whole location was rescanned in the meantime.
            guard let r, let session, self.session === session, !session.isScanning,
                  let current = session.root.descendant(atPath: path), let parent = current.parent else {
                self.showToast("Couldn’t rescan “\((path as NSString).lastPathComponent)”", systemImage: "exclamationmark.triangle")
                return
            }
            self.replace(current, in: parent, with: r.root, skippedParts: skippedParts)
            self.showToast("Rescanned “\(current.name)”", systemImage: "checkmark.circle")
        }
    }

    private func replace(_ old: FileNode, in parent: FileNode, with new: FileNode, skippedParts: Bool) {
        let focusPath = focus?.path
        let wasPartial = old.flags.contains(.scanning)
        new.name = old.name
        new.flags = old.flags.subtracting([.excluded, .skipped, .scanning]).union(new.flags.intersection([.unreadable]))
        new.parent = parent
        // A free-space node is only ever attached to volume roots, never here.
        new.children.removeAll { $0.isPseudo }
        if let i = parent.children.firstIndex(where: { $0 === old }) {
            parent.children[i] = new
        }
        // What a scan skipped was counted in "Unreadable & System" (disk in use, minus what the
        // scan read); now that it's been read, take it back out of there.
        if skippedParts, let root, new.size > old.size,
           let u = root.children.first(where: { $0.kind == .unaccounted }) {
            u.size = max(0, u.size - (new.size - old.size))
        }
        adjust(from: parent, size: new.size - old.size, files: new.fileCount - old.fileCount)
        if wasPartial { session?.didReadFully(new) }
        session?.contentDidChange()
        if let fp = focusPath, focus?.isSelfOrDescendant(of: old) == true {
            focus = root?.descendant(atPath: fp) ?? new
        }
        if selection?.isSelfOrDescendant(of: old) == true { selection = nil }
        applyFilters(full: true)
        session?.save()
    }

    private func adjust(from node: FileNode?, size: Int64, files: Int) {
        var n = node
        while let c = n {
            c.size += size
            c.fileCount += files
            n = c.parent
        }
    }

    // MARK: - Possible duplicates

    @ObservationIgnored private var duplicatesCache: (key: ObjectIdentifier, version: Int, groups: [DuplicateGroup])?
    @ObservationIgnored private var scopedDuplicatesCache: (key: ObjectIdentifier, version: Int, groups: [DuplicateGroup])?

    /// The possible duplicates in the folder shown on the map (see `Duplicates`), leaving out
    /// anything hidden. Nil while a scan is running, since the tree keeps changing until it's
    /// done. The whole scan is searched once per change to what's in it (not when something
    /// is hidden or shown), then narrowed down to the folder.
    func duplicates() -> [DuplicateGroup]? {
        guard let s = session, !s.isScanning, let focus else { return nil }
        let rootKey = ObjectIdentifier(s.root)
        let all: [DuplicateGroup]
        if let c = duplicatesCache, c.key == rootKey, c.version == s.contentVersion {
            all = c.groups
        } else {
            all = Duplicates.find(in: s.root)
            duplicatesCache = (rootKey, s.contentVersion, all)
            scopedDuplicatesCache = nil
        }
        let key = ObjectIdentifier(focus)
        if let c = scopedDuplicatesCache, c.key == key, c.version == treeVersion { return c.groups }
        let groups = Duplicates.groups(all, in: focus)
        scopedDuplicatesCache = (key, treeVersion, groups)
        return groups
    }

    /// Shows a copy from the duplicates list on the map by selecting it. If it's too small to
    /// have a box where the map is, the map zooms to its folder first.
    func showOnMap(_ node: FileNode) {
        guard isInteractive, let parent = node.parent else { return }
        let inView = focus.map { node.isDescendant(of: $0) } ?? false
        if !(inView && treemapView?.hasBox(for: node) == true) && parent !== focus { navigate(to: parent) }
        selection = node
    }

    // MARK: - Hide/Show menu amounts

    @ObservationIgnored private var hiddenFilesCache: (key: ObjectIdentifier, version: Int, size: Int64, files: Int)?

    /// What each of the Hide/Show menu's kinds of thing comes to in this scan, whether it's
    /// hidden or shown: Free Space, Unreadable & System Space and Still Scanning Space in bytes,
    /// and Hidden Files in bytes and files. Nil where there's none of it.
    struct HideAmounts {
        var freeSpace: Int64?
        var unaccounted: Int64?
        var unscanned: Int64?
        var hiddenSize: Int64 = 0
        var hiddenFiles = 0
    }

    func hideAmounts() -> HideAmounts {
        var a = HideAmounts()
        guard let s = session else { return a }
        let root = s.root
        for c in root.children {
            if c.kind == .freeSpace { a.freeSpace = c.size }
            if c.kind == .unaccounted { a.unaccounted = c.size }
        }
        if s.isPartial, let est = s.estimate {
            let read = root.children.reduce(Int64(0)) { $0 + ($1.isPseudo ? 0 : $1.size) }
            a.unscanned = max(0, est - read)
        }
        let key = ObjectIdentifier(root)
        if let c = hiddenFilesCache, c.key == key, c.version == treeVersion {
            a.hiddenSize = c.size
            a.hiddenFiles = c.files
        } else {
            // The topmost hidden items (a hidden folder holds everything inside it).
            var size: Int64 = 0, files = 0
            func walk(_ n: FileNode) {
                for c in n.children where !c.isPseudo {
                    if c.flags.contains(.hidden) {
                        size += c.size
                        files += c.fileCount
                    } else if c.kind == .directory {
                        walk(c)
                    }
                }
            }
            walk(root)
            hiddenFilesCache = (key, treeVersion, size, files)
            a.hiddenSize = size
            a.hiddenFiles = files
        }
        return a
    }

    // MARK: - Legend

    /// Total size per file category under the focus (only used in file-type color mode).
    /// Bytes per file-type category (`FileTypes` index, -1 for Other) under the current folder, largest first.
    func categoryTotals() -> [(Int, Int64)] {
        guard let focus else { return [] }
        let key = ObjectIdentifier(focus)
        let types = Preferences.shared.fileTypes
        if let c = legendCache, c.key == key, c.types == types {
            // This walks the whole subtree, so during a scan only redo it every few seconds.
            if c.version == treeVersion || (isScanning && Date().timeIntervalSince(c.date) < 3) { return c.value }
        }
        // Slot 0 is Other; category i is slot i + 1.
        var totals = [Int64](repeating: 0, count: types.categories.count + 1)
        func walk(_ n: FileNode, _ inherited: Int?) {
            if n.flags.contains(.excluded) { return }
            switch n.kind {
            case .file: totals[(inherited ?? types.category(of: n.fileExtension)) + 1] += n.displaySize
            case .directory:
                let cat = inherited ?? types.packageCategory(of: n)
                for c in n.children { walk(c, cat) }
            case .freeSpace, .unaccounted: break
            }
        }
        walk(focus, nil)
        let value = totals.indices.map { ($0 - 1, totals[$0]) }.filter { $0.1 > 0 }.sorted { $0.1 > $1.1 }
        legendCache = (key, treeVersion, Date(), types, value)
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
