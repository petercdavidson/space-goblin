import AppKit
import Quartz

/// Space Goblin is read-only: no action here may create, modify, move, or delete files,
/// or change their metadata (including "last opened" dates). Leave that to the Finder.
enum TreemapAction: Int {
    case quickLook, reveal, zoomIn, rescan, ignore, copyPath, skip, newScan
}

final class TreemapNSView: NSView {
    /// A kind of thing the map can point out: while the mouse is on its row in the Hide/Show
    /// menu, every box of that kind gets an outline and the rest of the map dims.
    enum Highlight: Equatable {
        case freeSpace, unaccounted, unscanned, hidden

        /// The Hide/Show menu rows, by title.
        static func forMenuTitle(_ title: String) -> Highlight? {
            // Rows may carry their amount after a tab (see `styleHideMenu`).
            switch title.split(separator: "\t", maxSplits: 1).first.map(String.init) ?? title {
            case "Free Space": .freeSpace
            case "Unreadable & System Space": .unaccounted
            case "Still Scanning Space": .unscanned
            case "Hidden Files": .hidden
            default: nil
            }
        }
    }

    var onHover: ((TreemapItem?, CGPoint) -> Void)?
    var onSelect: ((FileNode?) -> Void)?
    var onZoomIn: ((FileNode) -> Void)?
    var onZoomOut: (() -> Void)?
    var onAction: ((TreemapAction, FileNode) -> Void)?
    /// Hide a whole kind of block in this scan (right-click on free space and the like).
    var onHideBlock: ((TreemapItem.Kind) -> Void)?
    /// After each layout: the color index of each top-level item, and of the small-items cell
    /// (for the list beside the map).
    var onLayout: (([ObjectIdentifier: Int], Int?) -> Void)?
    private var lastColors: ([ObjectIdentifier: Int], Int?) = ([:], nil)

    private(set) var root: FileNode?
    private(set) var selection: FileNode?
    private var version = -1
    private var colorMode: ColorMode = .folder
    private var style = TreemapStyle()
    /// Multiplies animation lengths; 0 turns animation off (Settings → Zoom and hide animations).
    private var animationFactor: Double = 1
    private var animate: Bool { animationFactor > 0 }
    /// Holding Shift as an animation starts plays it this many times slower, as macOS once did.
    private static let slowMotion: Double = 8

    private var items: [TreemapItem] = []
    private var image: CGImage?
    private var layoutSize: CGSize = .zero
    private var layoutScale: CGFloat = 0
    private var hoverIndex: Int?
    private var selectionIndex: Int?
    private var magnifyAccumulator: CGFloat = 0

    private struct Transition {
        enum Kind { case zoomIn, zoomOut, morph }
        let start: CFTimeInterval
        let duration: CFTimeInterval
        let kind: Kind
        /// Morph: how long boxes that went away take to go (first), then the move, then how long
        /// new boxes take to appear (last), in seconds. They add up to `duration`.
        var removeTime: CFTimeInterval = 0
        var moveTime: CFTimeInterval = 0
        let oldImage: CGImage
        let newImage: CGImage
        /// Zoom in: the target's rect in the old layout. Zoom out: the old root's rect in the new layout.
        var rect: CGRect = .zero
        /// Morph: the boxes moving from the old layout to the new one, drawn in order.
        var pieces: [MorphPiece] = []
    }

    /// One box in a morph: it slides and resizes from its old rect to its new one, its old
    /// picture fading into its new one. A box that went away shrinks away; a new one grows in.
    private struct MorphPiece {
        let from: CGRect?
        let to: CGRect?
        let oldSlice: CGImage?
        let newSlice: CGImage?
        /// The boxes inside a folder that have pieces of their own, where they were (`from`
        /// coordinates) and where they go (`to` coordinates). The folder's pictures have them
        /// painted over with `maskColor` (the inside of the folder), so each box shows only
        /// once, a box that goes leaves a blank space, and there's room ready for one to appear.
        var oldMasks: [CGRect] = []
        var newMasks: [CGRect] = []
        var maskColor = Palette.background
    }

    private var transition: Transition?
    /// For `Snapshot.morphBench`: the boxes on the map now, and the pieces of the running morph.
    var debugItems: [TreemapItem] { items }
    var debugMorphPieces: Int? { transition?.kind == .morph ? transition?.pieces.count : nil }
    /// What the Hide/Show menu row under the mouse is about.
    private var highlight: Highlight? {
        didSet { if highlight != oldValue { highlightRects = nil; needsDisplay = true } }
    }
    /// The boxes `highlight` outlines, worked out when first drawn.
    private var highlightRects: [CGRect]?
    private var menuWatch: Timer?
    private var displayLink: CADisplayLink?
    /// True while a zoom animation runs (clicks and hover wait for it).
    private var isZooming: Bool { transition != nil }
    /// The tree is still growing (a live scan). Folders still being read are grayed out and
    /// can't be clicked or zoomed into, since their layout keeps moving; finished ones can.
    private(set) var isScanning = false
    /// How long the last layout + render took.
    private(set) var lastRebuildTime: TimeInterval = 0
    /// How long redrawing the map has been taking lately (any window). Live-scan refreshes are
    /// spaced out to a few times this, so a big map doesn't keep the app busy redrawing.
    @MainActor static var recentRenderCost: TimeInterval = 0
    private var scanEstimate: Int64?

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override var isOpaque: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        // Keep the map's dark background inside the map. Unclipped, it reached up under the
        // see-through toolbar (macOS 26), which then showed a dark band over the map.
        clipsToBounds = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        NotificationCenter.default.addObserver(self, selector: #selector(menuDidBeginTracking), name: NSMenu.didBeginTrackingNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(menuDidEndTracking), name: NSMenu.didEndTrackingNotification, object: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    // MARK: - Updates from SwiftUI

    func update(root newRoot: FileNode?, version newVersion: Int, selection newSelection: FileNode?,
                colorMode newMode: ColorMode, animationFactor newFactor: Double, scanning: Bool, scanEstimate: Int64?,
                style newStyle: TreemapStyle = TreemapStyle()) {
        animationFactor = newFactor
        let styleChanged = newStyle != style
        let oldStyle = style
        style = newStyle
        let estimateChanged = scanEstimate != self.scanEstimate
        self.scanEstimate = scanEstimate
        let wasScanning = isScanning
        isScanning = scanning
        if wasScanning != scanning { needsDisplay = true }
        let rootChanged = newRoot !== root
        if rootChanged {
            let oldRoot = root, oldItems = items, oldImage = image
            root = newRoot
            version = newVersion
            colorMode = newMode
            rebuild()
            if animate, let oldRoot, let newRoot, let oldImage, let newImage = image {
                startTransition(from: oldRoot, to: newRoot, oldItems: oldItems, oldImage: oldImage, newImage: newImage)
            }
            DispatchQueue.main.async { [weak self] in self?.refreshHover() }
        } else if newVersion != version || newMode != colorMode || estimateChanged || styleChanged {
            // Something was hidden or shown again (or a setting moved boxes around): slide the
            // boxes to their new places so it's easy to see what changed. Live-scan refreshes
            // cut straight to the new layout.
            let morph = animate && !scanning && !wasScanning && !estimateChanged
                && (newVersion != version || Self.movesBoxes(style: newStyle, from: oldStyle))
            let oldItems = items, oldImage = image, oldSize = layoutSize
            version = newVersion
            colorMode = newMode
            rebuild()
            if morph, let oldImage, let newImage = image, oldSize == layoutSize {
                startMorph(oldItems: oldItems, oldImage: oldImage, newImage: newImage)
            }
            DispatchQueue.main.async { [weak self] in self?.refreshHover() }
        }
        if newSelection !== selection || rootChanged {
            selection = newSelection
            updateSelectionIndex()
            needsDisplay = true
            if QLPreviewPanel.sharedPreviewPanelExists(), let panel = QLPreviewPanel.shared(), panel.isVisible,
               panel.dataSource === self {
                panel.reloadData()
            }
        }
    }

    private func rebuild() {
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        cancelMorph()
        guard let root, bounds.width > 4, bounds.height > 4 else {
            items = []
            image = nil
            needsDisplay = true
            return
        }
        items = TreemapLayout.build(root: root, bounds: bounds, scanEstimate: scanEstimate, style: style)
        let t0 = CFAbsoluteTimeGetCurrent()
        image = TreemapRenderer.render(items: items, size: bounds.size, scale: scale, mode: colorMode,
                                       settled: root.flags.contains(.scanning) ? items.map(isSettled) : nil, style: style)
        lastRebuildTime = CFAbsoluteTimeGetCurrent() - t0
        var colors: [ObjectIdentifier: Int] = [:]
        var others: Int?
        for it in items where it.parent == -1 {
            switch it.kind {
            case .directory, .file: colors[ObjectIdentifier(it.node)] = it.colorIndex
            case .aggregate: others = it.colorIndex
            default: break
            }
        }
        if colors != lastColors.0 || others != lastColors.1 {
            lastColors = (colors, others)
            DispatchQueue.main.async { [weak self] in self?.onLayout?(colors, others) }
        }
        if isScanning {
            Self.recentRenderCost = max(lastRebuildTime, Self.recentRenderCost * 0.8)
        }
        if ProcessInfo.processInfo.environment["SG_TRACE"] != nil {
            print(String(format: "rebuild: %d items in %.1fms", items.count, lastRebuildTime * 1000))
        }
        layoutSize = bounds.size
        layoutScale = scale
        highlightRects = nil
        hoverIndex = nil
        updateSelectionIndex()
        needsDisplay = true
    }

    /// Whether everything in an item has been read, so it's drawn in full color (and, during a
    /// scan, can be clicked and zoomed into) while the rest of the scan goes on.
    private func isSettled(_ item: TreemapItem) -> Bool {
        switch item.kind {
        case .directory, .aggregate: return !item.node.flags.contains(.scanning)
        case .file:
            if item.node.flags.contains(.scanning) { return false }  // a package drawn as a file
            guard let p = item.node.parent, p !== root else { return true }
            return !p.flags.contains(.scanning)
        case .freeSpace, .unaccounted: return true
        case .unscanned: return false
        }
    }

    /// During a live scan only finished items respond to clicks; a stopped scan's map is all usable.
    private func isActionable(_ item: TreemapItem) -> Bool { !isScanning || isSettled(item) }

    /// Whether the map has a box of its own for `node` (it's in view and big enough to draw).
    func hasBox(for node: FileNode) -> Bool {
        items.contains { $0.node === node && $0.kind != .aggregate }
    }

    private func updateSelectionIndex() {
        guard let selection else { selectionIndex = nil; return }
        selectionIndex = items.firstIndex { $0.node === selection && $0.kind != .aggregate }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        // Take keyboard focus so Space / Esc / Return work without clicking first.
        DispatchQueue.main.async { [weak self] in
            guard let self, let window = self.window else { return }
            window.makeFirstResponder(self)
        }
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        if newSize != layoutSize { rebuild() }
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        if let s = window?.backingScaleFactor, s != layoutScale { rebuild() }
    }

    // MARK: - Drawing

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.setFillColor(Palette.background.cg())
        ctx.fill(dirtyRect.intersection(bounds))

        if let t = transition {
            drawTransition(t, ctx)
            return
        }
        if let image {
            drawImage(image, in: CGRect(origin: .zero, size: layoutSize), ctx: ctx)
        }
        // Folders not fully read yet are drawn desaturated and a little dimmer (baked into the
        // image by `rebuild`), so they read as provisional; each snaps to full color as soon as
        // everything in it has been read.
        if let i = selectionIndex, i < items.count {
            let r = items[i].rect.insetBy(dx: -1, dy: -1)
            let rad = style.cornerRadius == 0 ? 0 : style.cornerRadius + 1
            ctx.addPath(roundedPath(r, rad))
            ctx.setStrokeColor(NSColor.controlAccentColor.cgColor)
            ctx.setLineWidth(3)
            ctx.strokePath()
            ctx.addPath(roundedPath(r.insetBy(dx: 2, dy: 2), max(0, rad - 2)))
            ctx.setStrokeColor(RGB.white.cg(0.8))
            ctx.setLineWidth(1)
            ctx.strokePath()
        }
        if let h = highlight { drawHighlight(h, ctx) }
        if let i = hoverIndex, i < items.count {
            let r = items[i].rect
            ctx.addPath(roundedPath(r, style.cornerRadius))
            ctx.setFillColor(RGB.white.cg(0.12))
            ctx.fillPath()
            ctx.addPath(roundedPath(r.insetBy(dx: 0.75, dy: 0.75), style.cornerRadius))
            ctx.setStrokeColor(RGB.white.cg(0.9))
            ctx.setLineWidth(1.5)
            ctx.strokePath()
        }
    }

    // MARK: - Highlight

    private func matches(_ item: TreemapItem, _ h: Highlight, shown: Set<ObjectIdentifier>) -> Bool {
        func has(_ n: FileNode) -> Bool {
            switch h {
            case .hidden: n.flags.contains(.hidden)
            default: false
            }
        }
        switch (h, item.kind) {
        case (.freeSpace, .freeSpace), (.unaccounted, .unaccounted), (.unscanned, .unscanned): return true
        case (.hidden, .directory), (.hidden, .file): return has(item.node)
        case (.hidden, .aggregate):
            // Small items lumped together: if any of them is one.
            return item.node.children.contains {
                !$0.flags.contains(.excluded) && !shown.contains(ObjectIdentifier($0)) && has($0)
            }
        default: return false
        }
    }

    private func drawHighlight(_ h: Highlight, _ ctx: CGContext) {
        if highlightRects == nil {
            let shown = Set(items.filter { $0.kind == .directory || $0.kind == .file }.map { ObjectIdentifier($0.node) })
            var rects: [CGRect] = []
            for it in items where matches(it, h, shown: shown) {
                // Inside a box that's already outlined, there's nothing more to point out.
                if rects.contains(where: { $0.contains(it.rect) }) { continue }
                rects.append(it.rect)
            }
            highlightRects = rects
        }
        // Nothing of the kind on the map (say it's hidden): leave the map as it is.
        guard let rects = highlightRects, !rects.isEmpty else { return }
        let outline = CGMutablePath()
        for r in rects { outline.addPath(roundedPath(r, style.cornerRadius)) }
        // Dim everything else.
        let dim = CGMutablePath()
        dim.addRect(bounds)
        dim.addPath(outline)
        ctx.addPath(dim)
        ctx.setFillColor(RGB.black.cg(0.55))
        ctx.fillPath(using: .evenOdd)
        // Then outline each one, with a dark edge so small ones stand out on any color.
        for (color, width) in [(RGB.black.cg(0.6), CGFloat(4)), (NSColor.systemYellow.cgColor, CGFloat(2))] {
            ctx.addPath(outline)
            ctx.setStrokeColor(color)
            ctx.setLineWidth(width)
            ctx.strokePath()
        }
    }

    /// While the window's Hide/Show menu is open, outlines what the row under the mouse is about.
    @objc private func menuDidBeginTracking(_ note: Notification) {
        guard let menu = note.object as? NSMenu, window?.isKeyWindow == true,
              menu.items.contains(where: { Highlight.forMenuTitle($0.title) == .hidden }),
              menu.items.contains(where: { $0.title == "Unhide All in This Scan" || $0.title == "Defaults for New Scans…" })
        else { return }
        styleHideMenu(menu)
        DispatchQueue.main.async { [weak self, weak menu] in
            if let self, let menu { self.styleHideMenu(menu) }
        }
        menuWatch?.invalidate()
        // NSMenu has no notice for the highlighted row, so look a few times a second.
        let timer = Timer(timeInterval: 0.05, repeats: true) { [weak self, weak menu] _ in
            MainActor.assumeIsolated {
                guard let self, let menu else { return }
                // SwiftUI puts its badges back whenever it updates the menu.
                if menu.items.contains(where: { $0.badge != nil }) { self.styleHideMenu(menu) }
                self.highlight = menu.highlightedItem.flatMap { Highlight.forMenuTitle($0.title) }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        menuWatch = timer
    }

    /// SwiftUI hands each row's amount over as a badge, which macOS draws as a pill. Show it
    /// as plain grey text lined up on the right instead, and grey out Still Scanning Space
    /// when no scan is running.
    private func styleHideMenu(_ menu: NSMenu) {
        let font = NSFont.menuFont(ofSize: 0)
        // Rows already done have their amount after a tab; leave them as they are.
        let rows = menu.items.filter {
            $0.badge != nil || (Highlight.forMenuTitle($0.title) != nil && !$0.title.contains("\t"))
        }
        guard !rows.isEmpty else { return }
        func width(_ s: String) -> CGFloat { (s as NSString).size(withAttributes: [.font: font]).width }
        func plain(_ item: NSMenuItem) -> String { item.title.split(separator: "\t", maxSplits: 1).first.map(String.init) ?? item.title }
        let tab = rows.map { width(plain($0)) + 28 + width($0.badge?.stringValue ?? "") }.max() ?? 0
        let para = NSMutableParagraphStyle()
        para.tabStops = [NSTextTab(textAlignment: .right, location: ceil(tab))]
        for item in rows {
            let title = plain(item)
            let dim = title == "Still Scanning Space" && !isScanning
            let text = NSMutableAttributedString(string: title, attributes: [
                .font: font, .paragraphStyle: para,
                .foregroundColor: dim ? NSColor.secondaryLabelColor : NSColor.labelColor,
            ])
            if let amount = item.badge?.stringValue {
                text.append(NSAttributedString(string: "\t" + amount, attributes: [
                    .font: font, .paragraphStyle: para, .foregroundColor: NSColor.secondaryLabelColor,
                ]))
                item.badge = nil
            }
            item.attributedTitle = text
        }
    }

    @objc private func menuDidEndTracking(_ note: Notification) {
        guard menuWatch != nil else { return }
        menuWatch?.invalidate()
        menuWatch = nil
        highlight = nil
    }

    private func roundedPath(_ r: CGRect, _ radius: CGFloat) -> CGPath {
        let rad = max(0, min(radius, r.width / 2, r.height / 2))
        return rad == 0 ? CGPath(rect: r, transform: nil) : CGPath(roundedRect: r, cornerWidth: rad, cornerHeight: rad, transform: nil)
    }

    private func drawImage(_ img: CGImage, in rect: CGRect, ctx: CGContext, alpha: CGFloat = 1) {
        ctx.saveGState()
        ctx.setAlpha(alpha)
        ctx.interpolationQuality = .medium
        ctx.translateBy(x: rect.minX, y: rect.maxY)
        ctx.scaleBy(x: 1, y: -1)
        ctx.draw(img, in: CGRect(origin: .zero, size: rect.size))
        ctx.restoreGState()
    }

    // MARK: - Zoom transitions

    private func startDisplayLink() {
        if displayLink == nil {
            let link = displayLink(target: self, selector: #selector(tick))
            link.add(to: .main, forMode: .common)
            displayLink = link
        }
    }

    private func startTransition(from oldRoot: FileNode, to newRoot: FileNode, oldItems: [TreemapItem],
                                 oldImage: CGImage, newImage: CGImage) {
        var rect: CGRect?
        var zoomIn = true
        if newRoot.isDescendant(of: oldRoot) {
            var target: FileNode? = newRoot
            while let t = target, t !== oldRoot {
                if let it = oldItems.first(where: { $0.node === t && $0.kind == .directory }) { rect = it.rect; break }
                target = t.parent
            }
        } else if oldRoot.isDescendant(of: newRoot) {
            zoomIn = false
            var target: FileNode? = oldRoot
            while let t = target, t !== newRoot {
                if let it = items.first(where: { $0.node === t && $0.kind == .directory }) { rect = it.rect; break }
                target = t.parent
            }
        }
        guard let rect, rect.width > 1, rect.height > 1 else { return }
        transition = Transition(start: CACurrentMediaTime(), duration: 0.32 * speed, kind: zoomIn ? .zoomIn : .zoomOut,
                                oldImage: oldImage, newImage: newImage, rect: rect)
        startDisplayLink()
        needsDisplay = true
    }

    /// How much longer than standard this animation runs: the speed setting, and Shift for slow motion.
    private var speed: Double {
        animationFactor * (NSEvent.modifierFlags.contains(.shift) ? Self.slowMotion : 1)
            * (Double(ProcessInfo.processInfo.environment["SG_DEMO_MORPH"] ?? "") ?? 1)
    }

    /// Settings that hide, show or regroup boxes, as opposed to ones dragged on a slider.
    private static func movesBoxes(style a: TreemapStyle, from b: TreemapStyle) -> Bool {
        a.sizeBy != b.sizeBy || a.fullSizeOnlineOnly != b.fullSizeOnlineOnly || a.packagesAsFiles != b.packagesAsFiles
            || a.combineChains != b.combineChains || a.folderNameDepth != b.folderNameDepth
    }

    /// Most pieces a morph cuts the map into. Past this, it falls back to the top two levels
    /// (and past that, no animation), so a big change never makes drawing slow.
    private static let morphPieceBudget = 2500

    /// Morphs the map from `oldItems` to the current layout, in up to three steps so it's easy
    /// to follow: boxes that went away go first, leaving a blank space; then the rest move to
    /// their new places, leaving room for anything new; then new boxes appear.
    ///
    /// The map is cut into pieces, each a box's picture that slides from its old place to its
    /// new one. Every box that comes or goes, at any depth, gets a piece, and so does every box
    /// beside it and around it on the way up to the top, so all of them can move. Elsewhere a
    /// box's contents ride along inside its picture. Tiny boxes also count, but there's a budget.
    private func startMorph(oldItems: [TreemapItem], oldImage: CGImage, newImage: CGImage) {
        // Every level first; if that's too many pieces, the top two levels (big boxes only).
        guard let m = buildMorph(oldItems: oldItems, oldImage: oldImage, newImage: newImage, deep: true)
                ?? buildMorph(oldItems: oldItems, oldImage: oldImage, newImage: newImage, deep: false),
              m.changed else { return }
        let speed = self.speed
        let removeTime = m.removed ? 0.25 * speed : 0
        let moveTime = 0.3 * speed
        let addTime = m.added ? 0.2 * speed : 0
        var t = Transition(start: CACurrentMediaTime(), duration: removeTime + moveTime + addTime, kind: .morph,
                           removeTime: removeTime, moveTime: moveTime, oldImage: oldImage, newImage: newImage)
        t.pieces = m.pieces
        transition = t
        animateMorph(t)
        needsDisplay = true
        if ProcessInfo.processInfo.environment["SG_TRACE"] != nil {
            print("morph: \(m.pieces.count) pieces (\(m.deep ? "every level" : "top two levels"))")
        }
    }

    /// The layers of the running morph, over the view.
    private var morphLayer: CALayer?

    private func cancelMorph() {
        morphLayer?.removeFromSuperlayer()
        morphLayer = nil
        if transition?.kind == .morph { transition = nil }
    }

    /// Plays a morph with Core Animation: each piece is a layer, so the graphics hardware moves
    /// them and nothing is redrawn while it runs, however many pieces there are.
    private func animateMorph(_ tr: Transition) {
        guard let host = layer else { transition = nil; return }
        morphLayer?.removeFromSuperlayer()
        let container = CALayer()
        container.frame = bounds
        container.masksToBounds = true
        container.isGeometryFlipped = host.contentsAreFlipped() == false
        // The animations are timed from `base` in the container's own time. The container waits,
        // paused at the start, until its pictures are on screen (see below), so a slow first
        // frame doesn't eat into the first step: boxes that go away only get a moment.
        let base: CFTimeInterval = 1
        let removeTime = tr.removeTime, moveTime = tr.moveTime
        let addTime = tr.duration - removeTime - moveTime
        let curve = CAMediaTimingFunction(controlPoints: 0.65, 0, 0.35, 1)
        func animate(_ l: CALayer, _ path: String, from: Any, to: Any, at start: CFTimeInterval, for d: CFTimeInterval) {
            guard d > 0 else { return }
            let a = CABasicAnimation(keyPath: path)
            a.fromValue = from
            a.toValue = to
            a.beginTime = base + start
            a.duration = d
            a.timingFunction = curve
            a.fillMode = .backwards  // hold the start value until it begins
            l.add(a, forKey: path)
        }
        func image(_ img: CGImage?, size: CGSize, masks: [CGRect], from base: CGRect, color: RGB) -> CALayer {
            let l = CALayer()
            l.frame = CGRect(origin: .zero, size: size)
            l.contents = img
            l.contentsScale = layoutScale
            l.contentsGravity = .resize
            for m in masks {
                let ml = CALayer()
                ml.frame = mapRect(m, from: base, to: l.frame)
                ml.backgroundColor = color.cg()
                l.addSublayer(ml)
            }
            return l
        }
        /// Scales and moves a layer whose frame is `to` so it covers `r` instead.
        func covering(_ r: CGRect, from to: CGRect) -> CATransform3D {
            let sx = max(r.width, 0.01) / to.width, sy = max(r.height, 0.01) / to.height
            return CATransform3DConcat(CATransform3DMakeScale(sx, sy, 1),
                                       CATransform3DMakeTranslation(r.midX - to.midX, r.midY - to.midY, 0))
        }
        func point(_ r: CGRect) -> CGRect { CGRect(x: r.midX, y: r.midY, width: 0, height: 0) }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for p in tr.pieces {
            switch (p.from, p.to) {
            case let (from?, to?):
                // Holds still while boxes go away, then slides from its old place to its new one,
                // its old picture fading into its new one.
                let piece = CALayer()
                piece.frame = to
                piece.addSublayer(image(p.newSlice, size: to.size, masks: p.newMasks, from: to, color: p.maskColor))
                let old = image(p.oldSlice, size: to.size, masks: p.oldMasks, from: from, color: p.maskColor)
                old.opacity = 0
                piece.addSublayer(old)
                animate(old, "opacity", from: 1, to: 0, at: removeTime, for: moveTime)
                if from != to {
                    animate(piece, "transform", from: covering(from, from: to), to: CATransform3DIdentity, at: removeTime, for: moveTime)
                }
                container.addSublayer(piece)
            case let (nil, to?):
                // Grows in once everything has made room.
                let piece = image(p.newSlice, size: to.size, masks: [], from: to, color: p.maskColor)
                piece.frame = to
                animate(piece, "opacity", from: 0, to: 1, at: removeTime + moveTime, for: addTime)
                animate(piece, "transform", from: covering(point(to), from: to), to: CATransform3DIdentity, at: removeTime + moveTime, for: addTime)
                container.addSublayer(piece)
            case let (from?, nil):
                // Shrinks away first.
                let piece = image(p.oldSlice, size: from.size, masks: [], from: from, color: p.maskColor)
                piece.frame = from
                piece.opacity = 0
                animate(piece, "opacity", from: 1, to: 0, at: 0, for: removeTime)
                animate(piece, "transform", from: CATransform3DIdentity, to: covering(point(from), from: from), at: 0, for: removeTime)
                container.addSublayer(piece)
            case (nil, nil): break
            }
        }
        container.speed = 0
        container.timeOffset = base
        // Developer aid: SG_DEMO_FREEZE=<0…1> holds every morph at that point, to look at it.
        let freeze = Double(ProcessInfo.processInfo.environment["SG_DEMO_FREEZE"] ?? "")
        if let f = freeze { container.timeOffset = base + f * tr.duration }
        host.addSublayer(container)
        CATransaction.commit()
        morphLayer = container
        guard freeze == nil else { return }
        // Start once the paused first frame has been shown (a couple of screen refreshes), so
        // the time it takes to put all the pictures on screen isn't taken out of the animation.
        FrameWaiter.afterFrames(2, in: self) { [weak self, weak container, weak host] in
            guard let self, let container, let host, self.morphLayer === container else { return }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            container.beginTime = host.convertTime(CACurrentMediaTime(), from: nil)
            container.timeOffset = base
            container.speed = 1
            CATransaction.commit()
            // When it's over, the view draws the new map again.
            DispatchQueue.main.asyncAfter(deadline: .now() + tr.duration) { [weak self, weak container] in
                guard let self, let container, self.morphLayer === container else { return }
                self.cancelMorph()
                self.needsDisplay = true
                self.refreshHover()
            }
        }
    }

    private struct Morph {
        var pieces: [MorphPiece] = []
        var changed = false, removed = false, added = false
        var deep = true
    }

    /// The pieces for a morph (see `startMorph`). `deep` false: only the top two levels, and
    /// only big boxes on the second. Nil if that would be more than the budget.
    private func buildMorph(oldItems: [TreemapItem], oldImage: CGImage, newImage: CGImage, deep: Bool) -> Morph? {
        struct Key: Hashable { let node: ObjectIdentifier; let kind: TreemapItem.Kind }
        func key(_ it: TreemapItem) -> Key { Key(node: ObjectIdentifier(it.node), kind: it.kind) }
        var oldIndex: [Key: Int] = [:]
        for (i, it) in oldItems.enumerated() { oldIndex[key(it)] = i }
        var newIndex: [Key: Int] = [:]
        for (i, it) in items.enumerated() { newIndex[key(it)] = i }
        func big(_ it: TreemapItem) -> Bool { it.rect.width * it.rect.height >= 400 }

        // Boxes that come or go whose folder stays (inside a folder that also comes or goes,
        // a box just rides along in its picture). Their folders, and those folders' folders up
        // to the top, are "opened up": everything directly inside them gets a piece.
        var opened = Set<Key>()
        func openUp(from parent: Int, in list: [TreemapItem]) {
            var p = parent
            while p >= 0, opened.insert(key(list[p])).inserted { p = list[p].parent }
        }
        func comesOrGoes(_ it: TreemapItem, in list: [TreemapItem], other: [Key: Int]) -> Bool {
            other[key(it)] == nil && (it.parent < 0 || other[key(list[it.parent])] != nil)
        }
        let added = items.indices.filter { comesOrGoes(items[$0], in: items, other: oldIndex) }
        let removed = oldItems.indices.filter { comesOrGoes(oldItems[$0], in: oldItems, other: newIndex) }
        if deep {
            for i in added { openUp(from: items[i].parent, in: items) }
            for i in removed { openUp(from: oldItems[i].parent, in: oldItems) }
        }

        func slice(_ img: CGImage, _ r: CGRect) -> CGImage? {
            let s = layoutScale
            return img.cropping(to: CGRect(x: r.minX * s, y: r.minY * s, width: r.width * s, height: r.height * s).integral)
        }
        func inside(_ parent: TreemapItem) -> RGB {
            let fill = Palette.directoryFill(colorIndex: parent.colorIndex, depth: parent.depth, mode: colorMode)
            return style.nestedPadding >= 1 && parent.expanded ? fill.mix(.black, 0.12) : fill
        }

        // Which boxes get a piece: the top level; everything inside an opened-up folder; and,
        // as before, big boxes on the second level (they move when their folder resizes).
        // A box only gets one if its folder has one, which holds since folders come first.
        var isPiece = [Bool](repeating: false, count: items.count)
        var budget = Self.morphPieceBudget
        for (i, it) in items.enumerated() {
            let wanted: Bool
            if it.parent < 0 {
                wanted = true
            } else if !isPiece[it.parent] {
                wanted = false
            } else if opened.contains(key(items[it.parent])) {
                wanted = true
            } else {
                // Not inside a folder that came along with it (that rides in the folder's picture).
                wanted = it.depth == 1 && big(it) && oldIndex[key(items[it.parent])] != nil
            }
            guard wanted else { continue }
            isPiece[i] = true
            budget -= 1
            if budget < 0 { return nil }
        }
        let goneCount = removed.filter { i in
            let p = oldItems[i].parent
            return p < 0 || newIndex[key(oldItems[p])].map { isPiece[$0] } == true
        }.count
        guard budget - goneCount >= 0 else { return nil }

        // Build them in map order (each folder, then what's inside it), so a folder and its
        // contents stay together above whatever they slide over. Boxes that went away go last,
        // so they're seen shrinking away (nothing else moves until they're gone).
        var m = Morph(deep: deep)
        var pieceAt: [Int: Int] = [:]  // item index in `items` → piece index
        for i in items.indices where isPiece[i] {
            let it = items[i]
            let old = oldIndex[key(it)].map { oldItems[$0] }
            if old?.rect != it.rect { m.changed = true }
            if old == nil { m.added = true }
            // Its folder's pictures get a blank space where it is (it has its own piece), so
            // nothing shows twice while the two move separately. Where it comes, the blank
            // stays until it appears.
            if it.parent >= 0, let pi = pieceAt[it.parent] {
                m.pieces[pi].newMasks.append(it.rect)
                if let old { m.pieces[pi].oldMasks.append(old.rect) }
                m.pieces[pi].maskColor = inside(items[it.parent])
            }
            pieceAt[i] = m.pieces.count
            m.pieces.append(MorphPiece(from: old?.rect, to: it.rect, oldSlice: old.flatMap { slice(oldImage, $0.rect) },
                                       newSlice: slice(newImage, it.rect)))
        }
        for i in removed.sorted(by: { oldItems[$0].depth < oldItems[$1].depth }) {
            let it = oldItems[i]
            if it.parent >= 0 {
                // Its folder stays (see `removed`): blank out its place there once it's gone.
                // If the folder has no piece, it rides along inside a bigger picture.
                guard let ni = newIndex[key(oldItems[it.parent])], let pi = pieceAt[ni] else { continue }
                m.pieces[pi].oldMasks.append(it.rect)
                m.pieces[pi].maskColor = inside(oldItems[it.parent])
            }
            m.changed = true
            m.removed = true
            m.pieces.append(MorphPiece(from: it.rect, to: nil, oldSlice: slice(oldImage, it.rect), newSlice: nil))
        }
        return m
    }

    @objc private func tick(_ link: CADisplayLink) {
        let now = CACurrentMediaTime()
        if let t = transition, now - t.start >= t.duration { transition = nil }
        needsDisplay = true
        if transition == nil {
            link.invalidate()
            displayLink = nil
        }
    }

    private func drawTransition(_ tr: Transition, _ ctx: CGContext) {
        let raw = min(1, max(0, (CACurrentMediaTime() - tr.start) / tr.duration))
        let t = CGFloat(raw < 0.5 ? 4 * raw * raw * raw : 1 - pow(-2 * raw + 2, 3) / 2)
        let b = CGRect(origin: .zero, size: layoutSize)
        // A morph is drawn by Core Animation (see `animateMorph`); behind it, just the background.
        if tr.kind == .morph { return }
        if tr.kind == .zoomIn {
            let frame = lerp(tr.rect, b, t)
            drawImage(tr.oldImage, in: mapRect(b, from: tr.rect, to: frame), ctx: ctx)
            drawImage(tr.newImage, in: frame, ctx: ctx, alpha: min(1, t * 1.6))
        } else {
            let frame = lerp(b, tr.rect, t)
            drawImage(tr.newImage, in: mapRect(b, from: tr.rect, to: frame), ctx: ctx)
            drawImage(tr.oldImage, in: frame, ctx: ctx, alpha: max(0, 1 - t * 1.4))
        }
    }

    private func lerp(_ a: CGRect, _ b: CGRect, _ t: CGFloat) -> CGRect {
        CGRect(x: a.minX + (b.minX - a.minX) * t, y: a.minY + (b.minY - a.minY) * t,
               width: a.width + (b.width - a.width) * t, height: a.height + (b.height - a.height) * t)
    }

    /// Where `r` lands if the rect `a` is mapped onto `b`.
    private func mapRect(_ r: CGRect, from a: CGRect, to b: CGRect) -> CGRect {
        let sx = b.width / a.width, sy = b.height / a.height
        return CGRect(x: b.minX + (r.minX - a.minX) * sx, y: b.minY + (r.minY - a.minY) * sy,
                      width: r.width * sx, height: r.height * sy)
    }

    // MARK: - Hit testing & hover

    func itemIndex(at p: CGPoint) -> Int? {
        for i in stride(from: items.count - 1, through: 0, by: -1) where items[i].rect.contains(p) {
            return i
        }
        return nil
    }

    func rect(for node: FileNode) -> CGRect? {
        items.first { $0.node === node && $0.kind != .aggregate }?.rect
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas { removeTrackingArea(area) }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }

    override func mouseMoved(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        setHover(isZooming ? nil : itemIndex(at: p), at: p)
    }

    override func mouseEntered(with event: NSEvent) { mouseMoved(with: event) }

    override func mouseExited(with event: NSEvent) {
        setHover(nil, at: .zero)
    }

    private func refreshHover() {
        guard let window else { return }
        let p = convert(window.mouseLocationOutsideOfEventStream, from: nil)
        if bounds.contains(p) && window.isKeyWindow {
            setHover(itemIndex(at: p), at: p)
        } else {
            setHover(nil, at: .zero)
        }
    }

    private func setHover(_ idx: Int?, at p: CGPoint) {
        if idx != hoverIndex {
            if let old = hoverIndex, old < items.count { setNeedsDisplay(items[old].rect.insetBy(dx: -4, dy: -4)) }
            if let idx { setNeedsDisplay(items[idx].rect.insetBy(dx: -4, dy: -4)) }
            hoverIndex = idx
        }
        onHover?(idx.map { items[$0] }, p)
    }

    // MARK: - Mouse

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        guard !isZooming else { return }
        let p = convert(event.locationInWindow, from: nil)
        let idx = itemIndex(at: p).flatMap { isActionable(items[$0]) ? $0 : nil }
        if event.clickCount == 2, let idx {
            let item = items[idx]
            switch item.kind {
            case .directory: onZoomIn?(item.chainEnd ?? item.node)
            case .aggregate: if item.node !== root { onZoomIn?(item.node) }
            case .file:
                onSelect?(item.node)
                toggleQuickLook()
            case .freeSpace, .unscanned, .unaccounted: break
            }
            return
        }
        onSelect?(idx.flatMap { selectableNode(items[$0]) })
    }

    override func otherMouseDown(with event: NSEvent) {
        // Mouse "back" button zooms out.
        if event.buttonNumber == 3 { onZoomOut?() } else { super.otherMouseDown(with: event) }
    }

    override func magnify(with event: NSEvent) {
        if event.phase == .began { magnifyAccumulator = 0 }
        magnifyAccumulator += event.magnification
        if magnifyAccumulator > 0.35 {
            magnifyAccumulator = -10  // one zoom per gesture
            let p = convert(event.locationInWindow, from: nil)
            if let idx = itemIndex(at: p), isActionable(items[idx]), let root {
                // Zoom one level towards the item under the pointer.
                var node: FileNode? = items[idx].node
                while let n = node, n.parent !== root { node = n.parent }
                if let n = node, n.isDirectory, n !== root, !isScanning || !n.flags.contains(.scanning) { onZoomIn?(n) }
            }
        } else if magnifyAccumulator < -0.35 && magnifyAccumulator > -5 {
            magnifyAccumulator = -10
            onZoomOut?()
        }
    }

    private func selectableNode(_ item: TreemapItem) -> FileNode? {
        switch item.kind {
        case .file, .directory: item.node
        case .aggregate: item.node === root ? nil : item.node
        case .freeSpace, .unscanned, .unaccounted: nil
        }
    }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 49: toggleQuickLook()  // space
        case 36, 76:  // return / enter
            if let s = selection, s.isDirectory, s !== root, !isScanning || !s.flags.contains(.scanning) { onZoomIn?(s) }
        case 53: onZoomOut?()  // escape
        case 123 where plainArrow(event): moveSelection(.left)
        case 124 where plainArrow(event): moveSelection(.right)
        case 125 where plainArrow(event): moveSelection(.down)
        case 126 where plainArrow(event): moveSelection(.up)
        default: super.keyDown(with: event)
        }
    }

    private func plainArrow(_ event: NSEvent) -> Bool {
        event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty
    }

    private enum Direction { case left, right, up, down }

    /// Arrow keys step between the top-level items of the current view (the focus's children),
    /// picking the nearest one in that direction. Return then zooms into a selected folder.
    private func moveSelection(_ dir: Direction) {
        guard let root else { return }
        let candidates = items.indices.filter {
            let it = items[$0]
            return (it.kind == .directory || it.kind == .file) && it.node.parent === root && isActionable(it)
        }
        guard !candidates.isEmpty else { return }
        // Start from the top-level item that holds the selection (it may be deeper down).
        var top: FileNode? = selection
        while let n = top, n.parent !== root { top = n.parent }
        guard let current = candidates.first(where: { items[$0].node === top }) else {
            onSelect?(items[candidates[0]].node)  // nothing selected yet: start with the largest
            return
        }
        let a = items[current].rect
        let tol: CGFloat = 2
        var best: (index: Int, score: CGFloat, offset: CGFloat)?
        for i in candidates where i != current {
            let b = items[i].rect
            let ahead: CGFloat, across: CGFloat, offset: CGFloat
            switch dir {
            case .right:
                guard b.minX >= a.maxX - tol else { continue }
                ahead = b.minX - a.maxX; across = max(0, max(a.minY, b.minY) - min(a.maxY, b.maxY)); offset = abs(b.midY - a.midY)
            case .left:
                guard b.maxX <= a.minX + tol else { continue }
                ahead = a.minX - b.maxX; across = max(0, max(a.minY, b.minY) - min(a.maxY, b.maxY)); offset = abs(b.midY - a.midY)
            case .down:
                guard b.minY >= a.maxY - tol else { continue }
                ahead = b.minY - a.maxY; across = max(0, max(a.minX, b.minX) - min(a.maxX, b.maxX)); offset = abs(b.midX - a.midX)
            case .up:
                guard b.maxY <= a.minY + tol else { continue }
                ahead = a.minY - b.maxY; across = max(0, max(a.minX, b.minX) - min(a.maxX, b.maxX)); offset = abs(b.midX - a.midX)
            }
            // Prefer items that line up with the current one, then the closest, then the most centered.
            let score = max(0, ahead) + across * 3
            if best == nil || score < best!.score - 0.5 || (abs(score - best!.score) <= 0.5 && offset < best!.offset) {
                best = (i, score, offset)
            }
        }
        if let best { onSelect?(items[best.index].node) }
    }

    // MARK: - Context menu

    override func menu(for event: NSEvent) -> NSMenu? {
        let p = convert(event.locationInWindow, from: nil)
        guard let idx = itemIndex(at: p) else { return nil }
        let item = items[idx]
        // Free space, unreadable & system space and the still-scanning block: just Hide.
        if let title = blockHideTitle(item.kind) {
            let menu = NSMenu()
            let kind = item.kind
            menu.addItem(ClosureMenuItem(title) { [weak self] in self?.onHideBlock?(kind) })
            return menu
        }
        guard item.kind == .file || item.kind == .directory || item.kind == .aggregate else { return nil }
        let node = item.node
        let actionable = isActionable(item)
        if actionable { onSelect?(node) }

        let menu = NSMenu()
        let title = item.kind == .aggregate
            ? "\(Fmt.count(item.aggregateCount)) small items in “\(node.displayName)”"
            : "\(item.label) — \(Fmt.amount(node))"
        let header = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)
        menu.addItem(.separator())

        func add(_ title: String, _ action: TreemapAction, symbol: String, enabled: Bool = true) {
            let mi = NSMenuItem(title: title, action: enabled ? #selector(menuAction(_:)) : nil, keyEquivalent: "")
            mi.target = self
            mi.tag = action.rawValue
            mi.representedObject = node
            mi.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            mi.isEnabled = enabled
            menu.addItem(mi)
        }
        add("Show in Finder", .reveal, symbol: "folder")
        menu.addItem(.separator())
        add("Zoom In", .zoomIn, symbol: "plus.magnifyingglass", enabled: actionable && node.isDirectory && node !== root)
        add("Rescan", .rescan, symbol: "arrow.clockwise", enabled: !isScanning)
        if item.kind == .directory && node !== root {
            add("New Scan of This Folder", .newScan, symbol: "plus.viewfinder", enabled: actionable)
        }
        add("Hide", .ignore, symbol: "eye.slash", enabled: node !== root)
        if isScanning && node.isDirectory && node.flags.contains(.scanning) && item.kind == .directory {
            add("Skip This Folder", .skip, symbol: "forward", enabled: true)
        }
        menu.addItem(.separator())
        add("Copy Path", .copyPath, symbol: "doc.on.doc")

        // Map settings that apply to what was clicked.
        var toggles: [NSMenuItem] = []
        func toggle(_ title: String, _ key: ReferenceWritableKeyPath<Preferences, Bool>) {
            let prefs = Preferences.shared
            let mi = ClosureMenuItem(title) { prefs[keyPath: key].toggle() }
            mi.state = prefs[keyPath: key] ? .on : .off
            toggles.append(mi)
        }
        // A combined folder ("a/b/c"), or any folder that would be combined with the setting on.
        if item.kind == .directory && (item.chainEnd != nil || wouldCombine(node)) {
            toggle("Combine Nested Folders", \.combineChains)
        }
        // A package, or anything inside one.
        if node.ancestry.contains(where: { $0.flags.contains(.package) }) {
            toggle("Show Packages as Files", \.packagesAsFiles)
        }
        if !toggles.isEmpty {
            menu.addItem(.separator())
            toggles.forEach(menu.addItem)
        }
        return menu
    }

    private func blockHideTitle(_ kind: TreemapItem.Kind) -> String? {
        switch kind {
        case .freeSpace: "Hide Free Space"
        case .unaccounted: "Hide Unreadable & System Space"
        case .unscanned: "Hide Still Scanning Space"
        default: nil
        }
    }

    /// Whether a folder is part of a chain Combine Nested Folders would draw as one box
    /// ("a/b/c"): it holds just one folder, or it's the only thing in a folder that does (and
    /// that folder isn't the one the map shows).
    private func wouldCombine(_ node: FileNode) -> Bool {
        let end = { (n: FileNode) in TreemapLayout.chainEnd(of: n, sizeBy: self.style.sizeBy, packagesAsFiles: self.style.packagesAsFiles) }
        if end(node) != nil { return true }
        guard let parent = node.parent, parent !== root, !TreemapLayout.drawsAsFile(parent, style) else { return false }
        return end(parent) != nil
    }

    @objc private func menuAction(_ sender: NSMenuItem) {
        guard let node = sender.representedObject as? FileNode,
              let action = TreemapAction(rawValue: sender.tag) else { return }
        if action == .quickLook {
            onSelect?(node)
            DispatchQueue.main.async { [weak self] in self?.toggleQuickLook(forceOpen: true) }
            return
        }
        onAction?(action, node)
    }

    // MARK: - Quick Look

    func toggleQuickLook(forceOpen: Bool = false) {
        guard let panel = QLPreviewPanel.shared() else { return }
        if !forceOpen && QLPreviewPanel.sharedPreviewPanelExists() && panel.isVisible {
            panel.orderOut(nil)
        } else {
            guard selection != nil else { return }
            window?.makeFirstResponder(self)
            panel.makeKeyAndOrderFront(nil)
            panel.reloadData()
        }
    }

    override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool { true }

    override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
        panel.dataSource = self
        panel.delegate = self
    }

    override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
        panel.dataSource = nil
        panel.delegate = nil
    }
}

extension TreemapNSView: QLPreviewPanelDataSource, QLPreviewPanelDelegate {
    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int {
        selection == nil ? 0 : 1
    }

    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! {
        selection?.url as NSURL?
    }

    func previewPanel(_ panel: QLPreviewPanel!, sourceFrameOnScreenFor item: (any QLPreviewItem)!) -> NSRect {
        guard let selection, let r = rect(for: selection), let window else { return .zero }
        return window.convertToScreen(convert(r, to: nil))
    }

    func previewPanel(_ panel: QLPreviewPanel!, handle event: NSEvent!) -> Bool {
        if event.type == .keyDown && event.keyCode == 49 {
            panel.orderOut(nil)
            return true
        }
        return false
    }
}

/// Runs something after the screen has refreshed a few times (for starting an animation once
/// its first frame is up).
@MainActor
private final class FrameWaiter: NSObject {
    private var remaining: Int
    private let action: () -> Void
    private var link: CADisplayLink?
    private static var live: Set<FrameWaiter> = []

    private init(_ frames: Int, _ action: @escaping () -> Void) {
        remaining = frames
        self.action = action
    }

    static func afterFrames(_ frames: Int, in view: NSView, _ action: @escaping () -> Void) {
        let w = FrameWaiter(frames, action)
        let link = view.displayLink(target: w, selector: #selector(tick))
        link.add(to: .main, forMode: .common)
        w.link = link
        live.insert(w)
    }

    @objc private func tick(_ link: CADisplayLink) {
        remaining -= 1
        guard remaining <= 0 else { return }
        link.invalidate()
        Self.live.remove(self)
        action()
    }
}
