import AppKit
import SwiftUI

struct TreemapScreen: View {
    let model: WindowModel
    private var prefs = Preferences.shared

    init(model: WindowModel) {
        self.model = model
    }

    private struct SessionState: Equatable {
        let id: UUID?
        let state: ScanSession.State?
    }

    var body: some View {
        Group {
            if let s = model.session, s.isScanning, prefs.scanDisplay == .progress {
                ScanProgressView(model: model, session: s)
            } else {
                map
            }
        }
        // On macOS 26 the toolbar is see-through. SwiftUI backgrounds reach up under it, so this
        // gives the toolbar something to show; without it the strip kept stale (black) pixels
        // after switching from Home until the window was resized.
        .background(Color(nsColor: .windowBackgroundColor))
        .onChange(of: SessionState(id: model.session?.id, state: model.session?.state)) { old, new in
            guard old.id == new.id, old.state == .scanning, let s = model.session else { return }
            switch new.state {
            case .done:
                model.sessionDidFinish()
                if let r = s.result {
                    model.showToast("Scan complete: \(Fmt.size(r.root.size)) in \(Fmt.duration(r.duration))", systemImage: "checkmark.circle")
                }
            case .failed:
                model.close(s)
                model.showAlert("Couldn’t scan “\(Fmt.abbreviate(s.path))”", "The folder may no longer exist or you may not have permission to read it.")
            default: break
            }
        }
    }

    private var map: some View {
        VStack(spacing: 0) {
            // The list sits beside the map, below the toolbar (and tab bar), rather than as a
            // full-height inspector running up beside the title bar.
            HStack(spacing: 0) {
                mapColumn
                if prefs.showList {
                    ListResizeHandle(width: Bindable(prefs).listWidth)
                    SidePanel(model: model)
                        .frame(width: prefs.listWidth)
                        .background(Color(nsColor: .windowBackgroundColor))
                }
            }
            StatusBar(model: model)
        }
    }

    private var mapColumn: some View {
        VStack(spacing: 0) {
            TreemapRepresentable(model: model, root: model.focus, version: model.treeVersion,
                                 selection: model.selection, colorMode: prefs.colorMode, animationFactor: prefs.animationSpeed.factor,
                                 scanning: model.isScanning, scanEstimate: model.scanEstimate, style: prefs.style)
                .overlay { HoverOverlay(model: model) }
                .overlay {
                    // Until the first bytes arrive.
                    if let s = model.session, s.isScanning, s.root.displaySize == 0, s.estimate == nil {
                        ScanPlaceholder(session: s)
                    }
                }
            if let s = model.session, s.isScanning {
                ScanProgressBar(model: model, session: s)
            } else if let s = model.session, s.isStopped {
                StoppedScanBar(model: model, session: s)
            }
        }
    }
}

/// The divider between the map and the list; drag it to resize the list.
struct ListResizeHandle: View {
    @Binding var width: Double
    var range: ClosedRange<Double> = 220...560
    @State private var startWidth: Double?

    var body: some View {
        Rectangle()
            .fill(Color(nsColor: .separatorColor))
            .frame(width: 1)
            .overlay {
                Color.clear
                    .frame(width: 9)
                    .contentShape(Rectangle())
                    .onHover { inside in
                        if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
                    }
                    .gesture(
                        DragGesture(minimumDistance: 1, coordinateSpace: .global)
                            .onChanged { v in
                                let start = startWidth ?? width
                                startWidth = start
                                width = min(range.upperBound, max(range.lowerBound, start - v.translation.width)).rounded()
                            }
                            .onEnded { _ in startWidth = nil }
                    )
            }
            .zIndex(1)
    }
}

struct TreemapRepresentable: NSViewRepresentable {
    let model: WindowModel
    let root: FileNode?
    let version: Int
    let selection: FileNode?
    let colorMode: ColorMode
    let animationFactor: Double
    let scanning: Bool
    let scanEstimate: Int64?
    let style: TreemapStyle

    func makeNSView(context: Context) -> TreemapNSView {
        let v = TreemapNSView(frame: .zero)
        let model = model
        v.onHover = { [weak model] item, point in
            model?.hover = item.map { HoverState(item: $0, point: point) }
        }
        v.onSelect = { [weak model] node in model?.selection = node }
        v.onZoomIn = { [weak model] node in model?.zoom(into: node) }
        v.onZoomOut = { [weak model] in model?.zoomOut() }
        v.onAction = { [weak model] action, node in model?.perform(action, on: node) }
        v.onHideBlock = { [weak model] kind in model?.hideBlocks(kind) }
        v.onLayout = { [weak model] colors, others in model?.mapColors = (colors, others) }
        model.treemapView = v
        return v
    }

    func updateNSView(_ v: TreemapNSView, context: Context) {
        v.update(root: root, version: version, selection: selection, colorMode: colorMode, animationFactor: animationFactor, scanning: scanning, scanEstimate: scanEstimate, style: style)
    }
}

// MARK: - Breadcrumbs

struct BreadcrumbBar: View {
    let model: WindowModel

    var body: some View {
        // Sizes live on FileNodes, which SwiftUI can't observe; reading treeVersion redraws on refresh.
        let _ = model.treeVersion
        let chain = model.focus?.ancestry ?? []
        let collapsed = chain.count > 5
        let visible: [FileNode] = collapsed ? [chain[0]] + chain.suffix(3) : chain
        let hidden: [FileNode] = collapsed ? Array(chain[1..<(chain.count - 3)]) : []

        HStack(spacing: 3) {
            ForEach(Array(visible.enumerated()), id: \.element.path) { i, node in
                if i > 0 {
                    chevron
                }
                if collapsed && i == 1 {
                    Menu {
                        ForEach(hidden, id: \.path) { n in
                            Button {
                                model.navigate(to: n)
                            } label: {
                                Label { Text(n.displayName) } icon: { Image(nsImage: Icons.icon(forPath: n.path)) }
                            }
                        }
                    } label: {
                        Image(systemName: "ellipsis")
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    chevron
                }
                crumb(node, isLast: i == visible.count - 1)
            }
        }
        .padding(.horizontal, 6)
        // Its full width: otherwise, when a size grows in place (a rescan, or a scan running),
        // the toolbar keeps the old width and cuts the size off.
        .fixedSize()
    }

    private var chevron: some View {
        Image(systemName: "chevron.compact.right")
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(.tertiary)
    }

    private func crumb(_ node: FileNode, isLast: Bool) -> some View {
        Button {
            model.navigate(to: node)
        } label: {
            HStack(spacing: 5) {
                Image(nsImage: Icons.icon(forPath: node.path))
                    .resizable()
                    .frame(width: 16, height: 16)
                Text(node.displayName)
                    .fontWeight(isLast ? .semibold : .regular)
                    .lineLimit(1)
                if isLast {
                    Text(Fmt.amount(node, used: true))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                        .fixedSize()
                }
            }
            .padding(.horizontal, 5)
            .padding(.vertical, 3)
            .contentShape(Rectangle())
        }
        .buttonStyle(CrumbButtonStyle(highlights: !isLast))
        .help(Fmt.place(node))
        .toolbarContextMenu {
            let rescan = ClosureMenuItem("Rescan") { model.rescan(node) }
            // A folder can't be rescanned while a scan runs (the whole location can: it restarts).
            rescan.isEnabled = !model.isScanning || node.isRoot
            var items = [ClosureMenuItem("Show in Finder") { model.perform(.reveal, on: node) },
                         ClosureMenuItem("Copy Path") { model.perform(.copyPath, on: node) },
                         .separator(),
                         rescan]
            if !node.isRoot {
                items.append(ClosureMenuItem("New Scan of This Folder") { model.newScan(of: node) })
            }
            return items
        }
    }
}

/// A path item: a faint rounded highlight under the mouse (darker while pressed) shows where a
/// click goes, like the toolbar's buttons. The folder already shown (the last one) has none.
private struct CrumbButtonStyle: ButtonStyle {
    let highlights: Bool
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background {
                if highlights && (hovering || configuration.isPressed) {
                    RoundedRectangle(cornerRadius: 6)
                        .fill(Color.primary.opacity(configuration.isPressed ? 0.16 : 0.08))
                }
            }
            .onHover { hovering = $0 }
    }
}

// MARK: - Toolbar menus

struct OptionsMenu: View {
    let model: WindowModel
    @Bindable private var prefs = Preferences.shared

    init(model: WindowModel) {
        self.model = model
    }

    var body: some View {
        Menu {
            OptionsMenuItems(model: model)
        } label: {
            Label("Options", systemImage: "gearshape")
        }
        .help("View options")
        .toolbarMenuOpensOnRightClick()
    }
}

/// The Options (gear) menu's items. Scanning, animation, rounding and spacing, and Full Disk
/// Access are in Settings.
struct OptionsMenuItems: View {
    let model: WindowModel
    @Bindable private var prefs = Preferences.shared

    var body: some View {
        Picker("Size Boxes By", selection: $prefs.sizeBy) {
            ForEach(SizeBy.allCases) { Text($0.title).tag($0) }
        }
        .pickerStyle(.inline)
        Divider()
        Picker("Color By", selection: $prefs.colorMode) {
            ForEach(ColorMode.allCases) { mode in
                Text(mode.title).tag(mode)
            }
        }
        .pickerStyle(.inline)
        Divider()
        Toggle("Show Online-Only Files at Full Size", isOn: $prefs.fullSizeOnlineOnly)
        Toggle("Show File Names", isOn: $prefs.showFileNames)
        Picker("Show Folder Names", selection: $prefs.folderNameDepth) {
            ForEach(FolderNameDepth.choices, id: \.self) { Text(FolderNameDepth.title($0)).tag($0) }
        }
        Toggle("Combine Nested Folders", isOn: $prefs.combineChains)
        Toggle("Show Packages as Files", isOn: $prefs.packagesAsFiles)
        Divider()
        // Only when there's somewhere to go (they'd just be grayed out at the top).
        if model.canZoomOut {
            Button("Zoom Out") { model.zoomOut() }
            Button("Go to Top") { if let r = model.root { model.navigate(to: r) } }
            Divider()
        }
        Button(model.isScanning ? "Restart Scan" : model.rescanTarget.map { "Rescan “\($0.displayName)”" } ?? "Rescan") { model.rescanCurrent() }
        Button("Show in Finder") { model.performOnSelection(.reveal) }.disabled(!model.isInteractive)
        Divider()
        // The same as Space Goblin → Settings… in the menu bar (gear and ⌘, included).
        SettingsLink { Label("Settings…", systemImage: "gearshape") }
            .keyboardShortcut(",", modifiers: .command)
    }
}

struct IgnoreMenu: View {
    let model: WindowModel

    var body: some View {
        Menu {
            IgnoreMenuItems(model: model)
        } label: {
            Label("Hide/Show", systemImage: activeCount > 0 ? "eye.slash.fill" : "eye.slash")
        }
        .help(activeCount > 0 ? "Hide/Show: \(activeCount) hide rule(s) on" : "Hide/Show free space, hidden files or specific items")
        .toolbarMenuOpensOnRightClick()
    }

    private var activeCount: Int {
        guard let scan = model.session?.path else { return 0 }
        let prefs = Preferences.shared
        return prefs.hideRules(in: scan).count + prefs.hiddenPaths(in: scan).count
    }
}

/// The Hide/Show (eye) menu's items. Everything here belongs to this window's scan: changing it
/// doesn't touch other scans, and new scans start from the defaults in Settings → Hide/Show.
struct IgnoreMenuItems: View {
    let model: WindowModel
    @Environment(\.openSettings) private var openSettings
    private var prefs: Preferences { .shared }

    private var scan: String? { model.session?.path }
    private var hiddenPaths: [String] { scan.map { prefs.hiddenPaths(in: $0) } ?? [] }

    private func rule(_ key: WritableKeyPath<HideRules, Bool>) -> Binding<Bool> {
        Binding {
            scan.map { prefs.hideRules(in: $0)[keyPath: key] } ?? false
        } set: { on in
            guard let scan else { return }
            var r = prefs.hideRules(in: scan)
            r[keyPath: key] = on
            prefs.setHideRules(r, in: scan)
        }
    }

    var body: some View {
        // Like layers in Adobe apps: an eye means it's shown, a slashed eye means it's hidden.
        // Click to switch. (Hiding takes something away, so it isn't shown as a check mark.)
        // Each row shows what it comes to in grey on the right. Free Space, Unreadable & System
        // Space and Still Scanning Space only happen on a disk scan, so a folder scan leaves
        // them out. Still Scanning Space goes last and is gone once the scan is complete; on a
        // stopped scan it's grey (it can still be switched).
        let _ = model.treeVersion
        let a = model.hideAmounts()
        let isDisk = model.session?.isVolume == true
        Section("Hide/Show") {
            if isDisk {
                eye("Free Space", rule(\.freeSpace), amount: a.freeSpace.map(Fmt.size))
                eye("Unreadable & System Space", rule(\.unaccounted), amount: a.unaccounted.map(Fmt.size))
            }
            eye("Hidden Files", rule(\.hidden), amount: hiddenAmount(a))
            // Only while some of the disk is still unread: a running or stopped scan.
            if isDisk, model.session?.isPartial == true {
                eye("Still Scanning Space", rule(\.unscanned), amount: a.unscanned.map(Fmt.size))
            }
        }
        if let scan, !hiddenPaths.isEmpty {
            Section("Items You’ve Hidden in This Scan") {
                ForEach(hiddenPaths, id: \.self) { path in
                    eye(Fmt.abbreviate(path), Binding(
                        get: { true },
                        set: { if !$0 { prefs.unignore(path, in: scan) } }
                    ))
                }
            }
        }
        Divider()
        if let scan, !hiddenPaths.isEmpty {
            Button("Unhide All in This Scan") { prefs.clearIgnored(in: scan) }
        }
        Button("Defaults for New Scans…") {
            SettingsTab.select(.hide)
            openSettings()
        }
    }

    /// Hidden Files: their size, or with Size By: Number of Files, how many.
    private func hiddenAmount(_ a: WindowModel.HideAmounts) -> String {
        if prefs.sizeBy == .items {
            return a.hiddenFiles == 0 ? "None" : a.hiddenFiles == 1 ? "1 file" : "\(Fmt.count(a.hiddenFiles)) files"
        }
        return a.hiddenSize == 0 ? "None" : Fmt.size(a.hiddenSize)
    }

    /// A menu item with an eye when the thing is shown (`hidden` off) and a slashed eye when it's
    /// hidden, and `amount` in grey on the right.
    private func eye(_ title: String, _ hidden: Binding<Bool>, amount: String? = nil) -> some View {
        Button { hidden.wrappedValue.toggle() } label: {
            Label { Text(title) } icon: { Image(nsImage: hidden.wrappedValue ? EyeIcon.slashed : EyeIcon.eye) }
        }
        // macOS draws the badge as a rounded label on the right. (TreemapNSView greys out
        // Still Scanning Space when no scan is running.)
        .badge(amount.map { Text($0) })
    }
}

/// The eyes in the Hide/Show menu and Settings → Hide/Show: open for shown, slashed for hidden.
/// They're drawn into plain images the same size (rather than used as SF Symbols), because some
/// macOS versions leave symbol images out of menus, which dropped the eyes and misaligned the
/// text in the Hide/Show menu.
enum EyeIcon {
    static let eye = make("eye", "Shown")
    static let slashed = make("eye.slash", "Hidden")

    private static let config = NSImage.SymbolConfiguration(pointSize: 13, weight: .regular)
    private static func symbol(_ name: String, _ label: String) -> NSImage {
        NSImage(systemSymbolName: name, accessibilityDescription: label)!.withSymbolConfiguration(config)!
    }
    /// Room for the bigger of the two, so the titles line up whichever eye a row has.
    private static let size: NSSize = {
        let a = symbol("eye", "").size, b = symbol("eye.slash", "").size
        return NSSize(width: ceil(max(a.width, b.width)), height: ceil(max(a.height, b.height)))
    }()

    private static func make(_ name: String, _ label: String) -> NSImage {
        let sym = symbol(name, label)
        let img = NSImage(size: size, flipped: false) { rect in
            let r = NSRect(x: rect.midX - sym.size.width / 2, y: rect.midY - sym.size.height / 2,
                           width: sym.size.width, height: sym.size.height)
            sym.draw(in: r)
            return true
        }
        img.isTemplate = true
        img.accessibilityDescription = label
        return img
    }
}

// MARK: - Hover info

struct HoverOverlay: View {
    let model: WindowModel
    @State private var cardSize = CGSize(width: 300, height: 140)

    var body: some View {
        GeometryReader { geo in
            if let hover = model.hover {
                let p = hover.point
                let w = cardSize.width, h = cardSize.height
                let x: CGFloat = {
                    var x = p.x + 18
                    if x + w > geo.size.width - 8 { x = p.x - w - 14 }
                    return max(8, x)
                }()
                let y: CGFloat = {
                    var y = p.y + 22
                    if y + h > geo.size.height - 8 { y = p.y - h - 14 }
                    return max(8, y)
                }()
                HoverCard(item: hover.item, focus: model.focus, stopped: model.session?.isStopped == true)
                    .fixedSize()
                    .onGeometryChange(for: CGSize.self) { $0.size } action: { cardSize = $0 }
                    .offset(x: x, y: y)
            }
        }
        .allowsHitTesting(false)
    }
}

struct HoverCard: View {
    let item: TreemapItem
    let focus: FileNode?
    /// The scan was stopped before it finished, so unread parts won't be read unless it's resumed.
    var stopped = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                icon.frame(width: 32, height: 32)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(.headline).lineLimit(2)
                    Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Divider()
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 10, verticalSpacing: 4) {
                if byFiles { filesRow }
                GridRow {
                    label("Size")
                    HStack(spacing: 6) {
                        Text(Fmt.size(item.size)).monospacedDigit()
                        if let focus, focus.displaySize > 0 {
                            Text(Fmt.percent(item.size, of: focus.displaySize)).foregroundStyle(.secondary)
                        }
                    }
                }
                if !byFiles { filesRow }
                if (item.kind == .directory || item.kind == .file) && item.node.onlineSize > 0 {
                    GridRow {
                        label("Online-only")
                        Text(onlineText).monospacedDigit()
                    }
                }
                if item.kind == .directory || item.kind == .file {
                    GridRow {
                        label("Modified")
                        Text(Fmt.date(item.node.modifiedDate))
                    }
                }
                if item.kind == .unaccounted {
                    GridRow(alignment: .top) {
                        label("Includes")
                        Text("Folders that couldn’t be read (or were skipped or hidden mid-scan), plus system space no folder shows: swap, local Time Machine snapshots and other system volumes.")
                            .frame(width: 230, alignment: .leading)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                if item.kind == .directory || item.kind == .file || item.kind == .aggregate {
                    GridRow(alignment: .top) {
                        label("Full Path")
                        Text(item.node.path)
                            .lineLimit(4)
                            .truncationMode(.middle)
                            .frame(width: 230, alignment: .leading)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .font(.callout)
            if item.kind == .directory || item.kind == .file {
                badges
            }
        }
        .padding(12)
        .frame(width: 320, alignment: .leading)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.white.opacity(0.12)))
        .shadow(color: .black.opacity(0.3), radius: 14, y: 6)
    }

    private var byFiles: Bool { Preferences.shared.sizeBy == .items }

    /// The files in a folder (or in the small items lumped together), with their share of the
    /// files in the folder shown on the map.
    @ViewBuilder private var filesRow: some View {
        let files: Int? = item.kind == .directory ? item.node.displayCount
            : item.kind == .aggregate ? item.aggregateFiles
            : item.kind == .file && byFiles ? 1 : nil
        if let files {
            GridRow {
                label("Files")
                HStack(spacing: 6) {
                    Text(Fmt.count(files)).monospacedDigit()
                    if let focus, focus.displayCount > 0 {
                        Text(Fmt.percent(Int64(files), of: Int64(focus.displayCount))).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    @ViewBuilder private var badges: some View {
        let f = item.node.flags
        let online = item.node.isOnlineOnly
        let owner = f.contains(.unreadable) ? nil : ownerText
        if f.contains(.unreadable) || owner != nil || f.contains(.hidden) || f.contains(.scanning) || online {
            HStack(spacing: 6) {
                if online { badge("Not downloaded", "icloud", .secondary) }
                if f.contains(.scanning) {
                    if stopped { badge("Not fully read", "pause.circle", .orange) }
                    else { badge("Still scanning", "hourglass", .tint) }
                }
                if f.contains(.unreadable) { badge("No access", "lock.fill", .orange) }
                else if let owner { badge(owner, "lock", .secondary) }
                if f.contains(.hidden) { badge("Hidden", "eye.slash", .secondary) }
            }
        }
    }

    /// How much is online-only: a file's full size, or for a folder the full size of the
    /// online-only files inside it. Either way they take no space on this Mac.
    private var onlineText: String {
        let n = item.node
        if n.kind == .file || n.isOnlineOnly { return "\(Fmt.size(n.onlineSize)) in the cloud, none on disk" }
        return "\(Fmt.size(n.onlineSize)) not downloaded"
    }

    /// Who owns the item, if it isn't you. Most such items are owned by root: apps from the
    /// App Store or an installer package, and system files. Checked on hover, not during the scan.
    private var ownerText: String? {
        guard item.kind == .directory || item.kind == .file else { return nil }
        var st = stat()
        guard lstat(item.node.path, &st) == 0, st.st_uid != getuid() else { return nil }
        if st.st_uid == 0 { return "Owned by the system (root)" }
        if let pw = getpwuid(st.st_uid), let name = String(validatingCString: pw.pointee.pw_name) {
            return "Owned by \(name)"
        }
        return "Owned by another user"
    }

    private func badge(_ text: String, _ symbol: String, _ style: some ShapeStyle) -> some View {
        Label(text, systemImage: symbol)
            .font(.caption)
            .foregroundStyle(style)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(.quaternary, in: Capsule())
    }

    private func label(_ s: String) -> some View {
        Text(s).foregroundStyle(.secondary).gridColumnAlignment(.trailing)
    }

    @ViewBuilder private var icon: some View {
        switch item.kind {
        case .freeSpace:
            Image(systemName: "internaldrive").font(.system(size: 24)).foregroundStyle(.secondary)
        case .unscanned:
            Image(systemName: stopped ? "pause.circle" : "hourglass").font(.system(size: 22)).foregroundStyle(.secondary)
        case .unaccounted:
            Image(systemName: "lock.fill").font(.system(size: 22)).foregroundStyle(.secondary)
        case .aggregate:
            Image(systemName: "square.grid.3x3.fill").font(.system(size: 22)).foregroundStyle(Palette.base(item.colorIndex).color)
        default:
            Image(nsImage: Icons.icon(forPath: item.node.path)).resizable()
        }
    }

    private var title: String {
        switch item.kind {
        case .aggregate: "\(Fmt.count(item.aggregateCount)) smaller items"
        case .freeSpace: "Free Space"
        case .unscanned: stopped ? "Not read yet" : "Still scanning"
        case .unaccounted: "Unreadable & System"
        default: item.chainEnd != nil ? item.label : item.node.displayName
        }
    }

    /// Names of the biggest folders still being read under a "still scanning" block.
    private var inProgress: String {
        let names = item.node.children
            .filter { $0.flags.contains(.scanning) && !$0.flags.contains(.excluded) }
            .sorted { $0.displaySize > $1.displaySize }
            .map(\.name)
        guard let first = names.first else { return "" }
        return names.count == 1 ? first : names.count == 2 ? "\(first) and \(names[1])" : "\(first) and \(names.count - 1) more"
    }

    private var subtitle: String {
        switch item.kind {
        case .aggregate: "in \(item.node.displayName)"
        case .freeSpace: "Available on \(item.node.root.displayName)"
        case .unscanned:
            stopped ? "The scan was stopped before it got to this space"
                : inProgress.isEmpty ? "Space in use that hasn’t been read yet" : "Reading " + inProgress
        case .unaccounted: "In use on \(item.node.root.displayName), but not visible to the scan"
        case .directory: item.node.flags.contains(.package) ? "Package" : "Folder"
        case .file where item.node.flags.contains(.package):
            Preferences.shared.colorMode == .fileType ? "Package · " + Preferences.shared.fileTypes.name(item.category) : "Package"
        case .file:
            Preferences.shared.colorMode == .fileType ? Preferences.shared.fileTypes.name(item.category) : (item.node.fileExtension.isEmpty ? "File" : item.node.fileExtension.uppercased() + " file")
        }
    }
}

// MARK: - Unreadable folders

/// The orange "N folders couldn't be read" warning. Clicking it opens a window (a sheet) listing them by cause.
struct UnreadableButton: View {
    let result: ScanResult
    @State private var showing = false

    var body: some View {
        Button { showing.toggle() } label: {
            Label("\(Fmt.count(result.unreadableCount)) folders couldn’t be read", systemImage: "exclamationmark.triangle.fill")
        }
        .buttonStyle(.plain)
        .foregroundStyle(.orange)
        .help("Show which folders couldn’t be read, and why")
        .sheet(isPresented: $showing) { UnreadableList(result: result, onDone: { showing = false }) }
    }
}

struct UnreadableList: View {
    let result: ScanResult
    var onDone: () -> Void = {}
    /// With Full Disk Access on, what macOS still blocks (EPERM) is protected for every app,
    /// so it isn't described as something Full Disk Access would fix.
    private let hasFullDiskAccess = Permissions.hasFullDiskAccess()

    private var groups: [(UnreadableFolder.Reason, [String])] {
        let byReason = Dictionary(grouping: result.unreadable, by: \.reason)
        return UnreadableFolder.Reason.allCases.compactMap { reason in
            guard let list = byReason[reason], !list.isEmpty else { return nil }
            return (reason, list.map(\.path).sorted())
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("\(Fmt.count(result.unreadableCount)) folders couldn’t be read", systemImage: "exclamationmark.triangle.fill")
                .font(.title3.weight(.semibold))
                .symbolRenderingMode(.multicolor)
            Text("Their contents aren’t counted, so totals can come out lower than the space actually in use.")
                .font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            List {
                ForEach(groups, id: \.0) { reason, paths in
                    Section {
                        ForEach(paths, id: \.self) { path in
                            HStack(spacing: 6) {
                                Image(nsImage: Icons.icon(forPath: path)).resizable().frame(width: 14, height: 14)
                                Text(Fmt.abbreviate(path)).lineLimit(1).truncationMode(.middle)
                                Spacer(minLength: 4)
                                Button {
                                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
                                } label: { Image(systemName: "magnifyingglass") }
                                .buttonStyle(.borderless)
                                .help("Show in Finder")
                                .disabled(reason == .vanished)
                            }
                            .font(.callout)
                        }
                    } header: {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("\(title(reason)) (\(Fmt.count(paths.count)))").font(.subheadline.weight(.semibold))
                            Text(explanation(reason))
                                .font(.caption).foregroundStyle(.secondary)
                                .lineLimit(2...5)
                                .fixedSize(horizontal: false, vertical: true)
                            if reason == .privacy && !hasFullDiskAccess {
                                Button("Open Full Disk Access Settings…") { Permissions.openFullDiskAccessSettings() }
                                    .controlSize(.small)
                                    .padding(.top, 2)
                            }
                        }
                        .textCase(nil)
                        .padding(.vertical, 4)
                    }
                }
            }
            .listStyle(.inset(alternatesRowBackgrounds: true))
            .frame(maxHeight: .infinity)
            HStack {
                if result.unreadable.count < result.unreadableCount {
                    Text("Showing the first \(Fmt.count(result.unreadable.count)).").font(.caption).foregroundStyle(.tertiary)
                }
                Spacer()
                Button("Done", action: onDone)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 720, height: 580)
    }

    private func title(_ r: UnreadableFolder.Reason) -> String {
        switch r {
        case .privacy: hasFullDiskAccess ? "Protected by macOS" : "Protected by macOS privacy"
        case .permissions: "Restricted by permissions"
        case .vanished: "Removed during the scan"
        case .other: "Other errors"
        case .skipped: "Skipped during the scan"
        }
    }

    private func explanation(_ r: UnreadableFolder.Reason) -> String {
        switch r {
        case .privacy where hasFullDiskAccess:
            "macOS keeps these closed even to apps with Full Disk Access: system folders guarded by System Integrity Protection, and some apps’ private data. That’s normal, and nothing on your side changes it."
        case .privacy:
            "macOS blocks apps from these (Mail, Messages, Safari, other apps’ data) unless they have Full Disk Access."
        case .permissions:
            "Owned by the system or by another user on this Mac, and not readable by your account. That’s normal, and Full Disk Access doesn’t change it."
        case .vanished:
            "Usually temporary or cache folders that were deleted between being listed and being read. Harmless."
        case .other:
            "These couldn’t be opened for another reason, such as a disk or network error."
        case .skipped:
            "You skipped these with Skip This Folder while they were being read. To read one now, right-click the folder that holds it and choose Rescan."
        }
    }
}

// MARK: - Status bar

struct StatusBar: View {
    let model: WindowModel

    var body: some View {
        let _ = model.treeVersion  // see BreadcrumbBar
        HStack(spacing: 12) {
            if let focus = model.focus {
                let byFiles = Preferences.shared.sizeBy == .items
                let size = Fmt.size(focus.usedDisplaySize)
                let files = Fmt.files(byFiles ? focus.displayCount : focus.fileCount)
                Text((byFiles ? "\(files) · \(size)" : "\(size) · \(files)") + (focus.flags.contains(.scanning) ? " so far" : ""))
                    .monospacedDigit()
            }
            if let r = model.result {
                Text("Scanned \(Fmt.relative(r.date)) in \(Fmt.duration(r.duration))")
                    .foregroundStyle(Fmt.ageStyle(r.date, otherwise: .tertiary))
                    .help("Scanned \(Fmt.date(r.date)). Turns orange after a day and red after a week.")
                if r.unreadableCount > 0 {
                    UnreadableButton(result: r)
                }
            }
            Spacer()
            if Preferences.shared.colorMode == .fileType {
                legend
            } else if let s = model.selection {
                HStack(spacing: 5) {
                    Image(nsImage: Icons.icon(forPath: s.path)).resizable().frame(width: 14, height: 14)
                    Text(s.displayName).lineLimit(1).truncationMode(.middle)
                    Text(Fmt.amount(s)).foregroundStyle(.secondary).monospacedDigit()
                }
                .frame(maxWidth: 360, alignment: .trailing)
            } else {
                Text("Arrow keys to select · Double-click or Return to zoom in · Esc to zoom out · Space for Quick Look")
                    .foregroundStyle(.tertiary)
            }
            VersionLabel()
        }
        .font(.caption)
        .lineLimit(1)
        .padding(.horizontal, 12)
        .frame(height: 28)
        .background(.bar)
        .overlay(alignment: .top) { Divider() }
    }

    /// File-type colors in this folder, biggest first. Click it to edit the categories.
    private var legend: some View {
        let types = Preferences.shared.fileTypes
        return SettingsLink {
            HStack(spacing: 10) {
                ForEach(model.categoryTotals().prefix(7), id: \.0) { cat, size in
                    HStack(spacing: 4) {
                        RoundedRectangle(cornerRadius: 2).fill(types.rgb(cat).color).frame(width: 9, height: 9)
                        Text(types.name(cat))
                        Text(Fmt.size(size)).foregroundStyle(.secondary).monospacedDigit()
                    }
                }
                Image(systemName: "slider.horizontal.3").foregroundStyle(.secondary)
            }
        }
        .buttonStyle(.plain)
        .simultaneousGesture(TapGesture().onEnded { SettingsTab.select(.fileTypes) })
        .help("Files are colored by extension. Click to change the categories, their colors and extensions (Settings → File Types).")
    }
}
