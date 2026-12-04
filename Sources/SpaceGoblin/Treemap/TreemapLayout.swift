import CoreGraphics
import Foundation

struct TreemapItem {
    enum Kind: UInt8 {
        case directory
        case file
        /// Many items too small to draw individually, lumped together.
        case aggregate
        case freeSpace
        /// Space in use that the scan couldn't see (see `FileNode.Kind.unaccounted`).
        case unaccounted
        /// During a live disk scan, the space not read yet. `node` is the root, `aggregateSize` the space.
        case unscanned
    }

    let kind: Kind
    /// The item itself, or for `.aggregate` / `.unscanned` the directory it belongs to.
    let node: FileNode
    let rect: CGRect
    let depth: Int
    let colorIndex: Int
    let category: FileCategory
    var aggregateCount = 0
    var aggregateSize: Int64 = 0
    /// Index of the enclosing directory item, or -1.
    var parent = -1
    /// Directory drawn with its children inside.
    var expanded = false
    /// Directory drawn with a name strip at the top.
    var hasHeader = false
    /// Combined folders (`TreemapStyle.combineChains`): the innermost folder of the chain that
    /// starts at `node`. Its children are what's drawn inside.
    var chainEnd: FileNode?

    var size: Int64 { kind == .aggregate || kind == .unscanned ? aggregateSize : node.displaySize }

    /// The name shown on the map: "a/b/c" for combined folders.
    var label: String {
        guard let end = chainEnd else { return node.name }
        var names: [String] = []
        var n: FileNode? = end
        while let c = n, c !== node { names.append(c.name); n = c.parent }
        names.append(node.name)
        return names.reversed().joined(separator: "/")
    }
}

enum TreemapLayout {
    /// Items whose area would be smaller than this (in points²) are lumped into an aggregate cell.
    static let minArea: Double = 81

    /// `scanEstimate`: during a live disk scan, the bytes in use on the disk, so the top level
    /// is drawn at its final size from the start.
    static func build(root: FileNode, bounds: CGRect, scanEstimate: Int64? = nil,
                      style: TreemapStyle = TreemapStyle()) -> [TreemapItem] {
        var items: [TreemapItem] = []
        items.reserveCapacity(2048)
        let inherited: FileCategory? = isApp(root) ? .application : nil
        layoutChildren(of: root, in: bounds.insetBy(dx: 2, dy: 2), depth: 0, colorIndex: nil,
                       category: inherited, parent: -1, estimate: scanEstimate, style: style, into: &items)
        return items
    }

    private static func isApp(_ n: FileNode) -> Bool {
        n.flags.contains(.package) && n.fileExtension == "app"
    }

    /// The children drawn on the map: not hidden, not empty.
    private static func visibleChildren(_ node: FileNode) -> [FileNode] {
        node.children.filter { !$0.flags.contains(.excluded) && $0.displaySize > 0 }
    }

    /// For a folder that holds nothing but one other folder (and so on), the innermost folder of
    /// that chain; nil when the folder holds anything else.
    static func chainEnd(of node: FileNode) -> FileNode? {
        var cur = node
        while true {
            let vis = visibleChildren(cur)
            guard vis.count == 1, let only = vis.first, only.kind == .directory, !only.isPseudo else { break }
            cur = only
        }
        return cur === node ? nil : cur
    }

    private static func layoutChildren(of node: FileNode, in rect: CGRect, depth: Int, colorIndex: Int?,
                                       category: FileCategory?, parent: Int, estimate: Int64? = nil,
                                       style: TreemapStyle, into items: inout [TreemapItem]) {
        guard rect.width >= 2, rect.height >= 2 else { return }
        var kids: [FileNode] = []
        var free: [FileNode] = []
        var total: Int64 = 0
        for c in visibleChildren(node) {
            if c.isPseudo {
                free.append(c)
            } else {
                kids.append(c)
                total += c.displaySize
            }
        }
        // During a live disk scan, the part of the disk not read yet.
        var pending: Int64 = 0
        if node.isRoot, node.flags.contains(.scanning), let estimate {
            pending = max(0, estimate - total)
        }
        let freeTotal = free.reduce(Int64(0)) { $0 + $1.displaySize }
        let grand = total + pending + freeTotal
        guard grand > 0 else { return }

        // Items too small to draw are lumped into one cell.
        let scale = Double(rect.width * rect.height) / Double(grand)
        var shown: [FileNode] = []
        var aggCount = 0
        var aggSize: Int64 = 0
        for k in kids {
            if Double(k.displaySize) * scale < minArea {
                aggCount += 1
                aggSize += k.displaySize
            } else {
                shown.append(k)
            }
        }
        if aggCount <= 1 { shown = kids; aggCount = 0; aggSize = 0 }

        // Order: folders and files, small items, still scanning, unaccounted and free space.
        var values = shown.map { Double($0.displaySize) }
        let aggIndex = aggCount > 0 ? values.count : -1
        if aggCount > 0 { values.append(Double(aggSize)) }
        let pendingIndex = pending > 0 ? values.count : -1
        if pending > 0 { values.append(Double(pending)) }
        let freeStart = values.count
        values += free.map { Double($0.displaySize) }

        let pad = style.nestedPadding
        let headerH = style.headerHeight

        // Largest first, then still scanning and free space, which squarify leaves in the lower right.
        let rects = squarify(values, in: rect)
        for (i, raw) in rects.enumerated() {
            let isFolder = i < shown.count && shown[i].kind == .directory
            let isFileLike = (i < shown.count && !isFolder) || i == aggIndex
            let g = isFileLike ? style.fileGap : style.boxGap
            let r = align(raw).insetBy(dx: g, dy: g)
            guard r.width >= 1, r.height >= 1 else { continue }
            let ci = colorIndex ?? (i % Palette.bases.count)

            if i == aggIndex {
                var item = TreemapItem(kind: .aggregate, node: node, rect: r, depth: depth, colorIndex: ci, category: category ?? .other)
                item.aggregateCount = aggCount
                item.aggregateSize = aggSize
                item.parent = parent
                items.append(item)
                continue
            }
            if i == pendingIndex {
                var item = TreemapItem(kind: .unscanned, node: node, rect: r, depth: depth, colorIndex: ci, category: .other)
                item.aggregateSize = pending
                item.parent = parent
                items.append(item)
                continue
            }
            if i >= freeStart {
                let p = free[i - freeStart]
                var item = TreemapItem(kind: p.kind == .freeSpace ? .freeSpace : .unaccounted, node: p, rect: r,
                                       depth: depth, colorIndex: ci, category: .other)
                item.parent = parent
                items.append(item)
                continue
            }

            let child = shown[i]
            switch child.kind {
            case .freeSpace, .unaccounted:
                break  // handled above
            case .file:
                var item = TreemapItem(kind: .file, node: child, rect: r, depth: depth, colorIndex: ci,
                                       category: category ?? FileCategory.of(child.fileExtension))
                item.parent = parent
                items.append(item)
            case .directory:
                let end = style.combineChains ? chainEnd(of: child) : nil
                var cat: FileCategory? = category ?? (isApp(child) ? .application : nil)
                if cat == nil, let end {
                    var n: FileNode? = end
                    while let c = n, c !== child { if isApp(c) { cat = .application; break }; n = c.parent }
                }
                let idx = items.count
                let header = style.showsFolderName(depth: depth)
                let canExpand = header
                    ? r.width >= 2 * pad + 16 && r.height >= headerH + 8
                    : r.width >= 2 * pad + 8 && r.height >= 2 * pad + 8
                var item = TreemapItem(kind: .directory, node: child, rect: r, depth: depth, colorIndex: ci, category: cat ?? .other)
                item.parent = parent
                item.expanded = canExpand
                item.hasHeader = header
                item.chainEnd = end
                items.append(item)
                if canExpand {
                    let inner = header
                        ? CGRect(x: r.minX + pad, y: r.minY + headerH,
                                 width: r.width - 2 * pad, height: r.height - headerH - pad)
                        : r.insetBy(dx: pad, dy: pad)
                    layoutChildren(of: end ?? child, in: inner, depth: depth + 1, colorIndex: ci,
                                   category: cat, parent: idx, style: style, into: &items)
                }
            }
        }
    }

    /// Snap to whole points so edges stay crisp.
    private static func align(_ r: CGRect) -> CGRect {
        let x0 = r.minX.rounded(), y0 = r.minY.rounded()
        let x1 = r.maxX.rounded(), y1 = r.maxY.rounded()
        return CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
    }

    /// Squarified treemap (Bruls, Huizing, van Wijk). Best with `values` sorted descending.
    /// Fills from the top left; the last value always ends up in the bottom-right corner.
    static func squarify(_ values: [Double], in rect: CGRect) -> [CGRect] {
        var result = [CGRect](repeating: .zero, count: values.count)
        let total = values.reduce(0, +)
        guard total > 0, rect.width > 0, rect.height > 0 else { return result }
        let scale = Double(rect.width * rect.height) / total
        let areas = values.map { $0 * scale }
        var remaining = rect
        var i = 0

        func worst(_ maxA: Double, _ minA: Double, _ sum: Double, _ side: Double) -> Double {
            let s2 = side * side, sum2 = sum * sum
            return max(s2 * maxA / sum2, sum2 / (s2 * minA))
        }

        while i < areas.count {
            let w = Double(remaining.width), h = Double(remaining.height)
            if w <= 0 || h <= 0 { break }
            let side = min(w, h)
            var end = i + 1
            var sum = areas[i]
            var best = worst(areas[i], areas[i], sum, side)
            while end < areas.count {
                let newSum = sum + areas[end]
                let wv = worst(areas[i], max(areas[end], 1e-9), newSum, side)
                if wv > best { break }
                best = wv
                sum = newSum
                end += 1
            }
            let isLast = end >= areas.count
            if w >= h {
                // Column on the left.
                let colW = isLast ? w : sum / h
                var y = Double(remaining.minY)
                for k in i..<end {
                    let ih = k == end - 1 ? Double(remaining.maxY) - y : areas[k] / colW
                    result[k] = CGRect(x: Double(remaining.minX), y: y, width: colW, height: ih)
                    y += ih
                }
                remaining = CGRect(x: Double(remaining.minX) + colW, y: Double(remaining.minY),
                                   width: max(0, w - colW), height: h)
            } else {
                // Row on top.
                let rowH = isLast ? h : sum / w
                var x = Double(remaining.minX)
                for k in i..<end {
                    let iw = k == end - 1 ? Double(remaining.maxX) - x : areas[k] / rowH
                    result[k] = CGRect(x: x, y: Double(remaining.minY), width: iw, height: rowH)
                    x += iw
                }
                remaining = CGRect(x: Double(remaining.minX), y: Double(remaining.minY) + rowH,
                                   width: w, height: max(0, h - rowH))
            }
            i = end
        }
        return result
    }
}
