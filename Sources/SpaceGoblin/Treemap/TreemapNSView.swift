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
        case freeSpace, unaccounted, unscanned, hidden, restricted

        /// The Hide/Show menu rows, by title.
        static func forMenuTitle(_ title: String) -> Highlight? {
            switch title {
            case "Free Space": .freeSpace
            case "Unreadable & System Space": .unaccounted
            case "Still Scanning Space": .unscanned
            case "Hidden Files": .hidden
            case "Restricted Files": .restricted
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
        /// A moving folder's boxes inside it that go away (`from` coordinates) or appear (`to`
        /// coordinates). Its pictures have them painted over with `maskColor` (the inside of the
        /// folder), so they leave a blank space while going, and there's room ready for them to
        /// appear in.
        var oldMasks: [CGRect] = []
        var newMasks: [CGRect] = []
        var maskColor = Palette.background
    }

    private var transition: Transition?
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
            case .restricted: n.kind == .file && n.flags.contains(.restricted)
            default: false
            }
        }
        switch (h, item.kind) {
        case (.freeSpace, .freeSpace), (.unaccounted, .unaccounted), (.unscanned, .unscanned): return true
        case (.hidden, .directory), (.hidden, .file), (.restricted, .file): return has(item.node)
        case (.hidden, .aggregate), (.restricted, .aggregate):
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
              menu.items.contains(where: { $0.title == "Hidden Files" }),
              menu.items.contains(where: { $0.title == "Free Space" }) else { return }
        menuWatch?.invalidate()
        // NSMenu has no notice for the highlighted row, so look a few times a second.
        let timer = Timer(timeInterval: 0.05, repeats: true) { [weak self, weak menu] _ in
            MainActor.assumeIsolated {
                self?.highlight = menu?.highlightedItem.flatMap { Highlight.forMenuTitle($0.title) }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        menuWatch = timer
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
    }

    /// Settings that hide, show or regroup boxes, as opposed to ones dragged on a slider.
    private static func movesBoxes(style a: TreemapStyle, from b: TreemapStyle) -> Bool {
        a.sizeBy != b.sizeBy || a.fullSizeOnlineOnly != b.fullSizeOnlineOnly || a.packagesAsFiles != b.packagesAsFiles
            || a.combineChains != b.combineChains || a.folderNameDepth != b.folderNameDepth
    }

    /// Morphs the top two levels of boxes from `oldItems` to the current layout, in up to three
    /// steps so it's easy to follow: boxes that went away go first, leaving a blank space; then
    /// the rest move to their new places, leaving room for anything new; then new boxes appear.
    private func startMorph(oldItems: [TreemapItem], oldImage: CGImage, newImage: CGImage) {
        struct Key: Hashable { let node: ObjectIdentifier; let kind: TreemapItem.Kind }
        func key(_ it: TreemapItem) -> Key { Key(node: ObjectIdentifier(it.node), kind: it.kind) }
        // Deeper boxes ride along inside their parents' pictures; tiny ones aren't worth a piece.
        func eligible(_ it: TreemapItem) -> Bool { it.depth == 0 || (it.depth == 1 && it.rect.width * it.rect.height >= 400) }
        let olds = oldItems.filter(eligible)
        let news = items.filter(eligible)
        guard olds.count + news.count < 1500 else { return }
        var oldByKey: [Key: TreemapItem] = [:]
        for it in olds { oldByKey[key(it)] = it }
        let newKeys = Set(news.map(key))
        // Top-level boxes in both layouts: a box inside one of them that comes or goes gets a
        // piece of its own and a blank space in the folder's pictures. Inside a folder that
        // itself comes or goes, it just rides along in the folder's picture.
        let movingTop = Set(news.filter { $0.depth == 0 && oldByKey[key($0)] != nil }.map(key))
        var changed = false, removed = false, added = false
        func slice(_ img: CGImage, _ r: CGRect) -> CGImage? {
            let s = layoutScale
            return img.cropping(to: CGRect(x: r.minX * s, y: r.minY * s, width: r.width * s, height: r.height * s).integral)
        }
        func inside(_ parent: TreemapItem) -> RGB {
            let fill = Palette.directoryFill(colorIndex: parent.colorIndex, depth: parent.depth, mode: colorMode)
            return style.nestedPadding >= 1 && parent.expanded ? fill.mix(.black, 0.12) : fill
        }
        var pieces: [MorphPiece] = []
        var topIndex: [Key: Int] = [:]
        for depth in 0...1 {
            for it in news where it.depth == depth {
                let old = oldByKey[key(it)]
                if old?.rect != it.rect { changed = true }
                if old == nil {
                    // New inside a folder that's also new: it comes with the folder.
                    if depth == 1, it.parent >= 0, !movingTop.contains(key(items[it.parent])) { continue }
                    added = true
                    if depth == 1, let pi = topIndex[key(items[it.parent])] {
                        pieces[pi].newMasks.append(it.rect)
                        pieces[pi].maskColor = inside(items[it.parent])
                    }
                }
                if depth == 0 { topIndex[key(it)] = pieces.count }
                pieces.append(MorphPiece(from: old?.rect, to: it.rect, oldSlice: old.flatMap { slice(oldImage, $0.rect) },
                                         newSlice: slice(newImage, it.rect)))
            }
            // Boxes that went away go on top, so they're seen shrinking away.
            for it in olds where it.depth == depth && !newKeys.contains(key(it)) {
                changed = true
                if depth == 1, it.parent >= 0 {
                    let parent = oldItems[it.parent]
                    guard movingTop.contains(key(parent)) else { continue }
                    if let pi = topIndex[key(parent)] {
                        pieces[pi].oldMasks.append(it.rect)
                        pieces[pi].maskColor = inside(parent)
                    }
                }
                removed = true
                pieces.append(MorphPiece(from: it.rect, to: nil, oldSlice: slice(oldImage, it.rect), newSlice: nil))
            }
        }
        guard changed else { return }
        let speed = self.speed
        let removeTime = removed ? 0.2 * speed : 0
        let moveTime = 0.3 * speed
        let addTime = added ? 0.2 * speed : 0
        var t = Transition(start: CACurrentMediaTime(), duration: removeTime + moveTime + addTime, kind: .morph,
                           removeTime: removeTime, moveTime: moveTime, oldImage: oldImage, newImage: newImage)
        t.pieces = pieces
        transition = t
        startDisplayLink()
        needsDisplay = true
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
        let elapsed = CACurrentMediaTime() - tr.start
        func ease(_ raw: Double) -> CGFloat {
            let raw = min(1, max(0, raw))
            return CGFloat(raw < 0.5 ? 4 * raw * raw * raw : 1 - pow(-2 * raw + 2, 3) / 2)
        }
        let t = ease(elapsed / tr.duration)
        let b = CGRect(origin: .zero, size: layoutSize)
        if tr.kind == .morph {
            let addTime = tr.duration - tr.removeTime - tr.moveTime
            let goT = tr.removeTime > 0 ? ease(elapsed / tr.removeTime) : 1
            let moveT = ease((elapsed - tr.removeTime) / tr.moveTime)
            let comeT = addTime > 0 ? ease((elapsed - tr.removeTime - tr.moveTime) / addTime) : 1
            func point(_ r: CGRect) -> CGRect { CGRect(x: r.midX, y: r.midY, width: 0, height: 0) }
            /// A folder's picture with the spaces of boxes that come or go painted over.
            func draw(_ img: CGImage, from base: CGRect, in frame: CGRect, masks: [CGRect], color: RGB, alpha: CGFloat) {
                guard !masks.isEmpty else { drawImage(img, in: frame, ctx: ctx, alpha: alpha); return }
                ctx.saveGState()
                ctx.setAlpha(alpha)
                ctx.beginTransparencyLayer(auxiliaryInfo: nil)
                drawImage(img, in: frame, ctx: ctx)
                ctx.setFillColor(color.cg())
                for m in masks { ctx.fill(mapRect(m, from: base, to: frame)) }
                ctx.endTransparencyLayer()
                ctx.restoreGState()
            }
            for p in tr.pieces {
                switch (p.from, p.to) {
                case let (from?, to?):
                    let frame = lerp(from, to, moveT)
                    if let n = p.newSlice { draw(n, from: to, in: frame, masks: p.newMasks, color: p.maskColor, alpha: 1) }
                    if let o = p.oldSlice, moveT < 1 {
                        draw(o, from: from, in: frame, masks: p.oldMasks, color: p.maskColor, alpha: 1 - moveT)
                    }
                case let (nil, to?):
                    if comeT > 0, let n = p.newSlice { drawImage(n, in: lerp(point(to), to, comeT), ctx: ctx, alpha: comeT) }
                case let (from?, nil):
                    if goT < 1, let o = p.oldSlice { drawImage(o, in: lerp(from, point(from), goT), ctx: ctx, alpha: 1 - goT) }
                case (nil, nil): break
                }
            }
            return
        }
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
