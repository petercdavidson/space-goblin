import CoreGraphics
import Foundation

struct TreemapItem {
    enum Kind: UInt8 {
        case directory
        case file
        /// Many items too small to draw individually, lumped together.
        case aggregate
        case freeSpace
        /// A folder's contents that a live scan hasn't finished reading. `node` is that folder,
        /// `aggregateSize` the space, `aggregateCount` the number of unfinished subfolders.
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
    /// Directory drawn with a header and its children inside.
    var expanded = false

    var size: Int64 { kind == .aggregate || kind == .unscanned ? aggregateSize : node.displaySize }
}

enum TreemapLayout {
    static let headerHeight: CGFloat = 17
    static let padding: CGFloat = 3
    static let gap: CGFloat = 1
    /// Items whose area would be smaller than this (in points²) are lumped into an aggregate cell.
    static let minArea: Double = 81

    /// `scanEstimate`: during a live disk scan, the bytes in use on the disk, so the top level
    /// is drawn at its final size from the start.
    static func build(root: FileNode, bounds: CGRect, scanEstimate: Int64? = nil) -> [TreemapItem] {
        var items: [TreemapItem] = []
        items.reserveCapacity(2048)
        let inherited: FileCategory? = isApp(root) ? .application : nil
        layoutChildren(of: root, in: bounds.insetBy(dx: 2, dy: 2), depth: 0, colorIndex: nil,
                       category: inherited, parent: -1, estimate: scanEstimate, into: &items)
        return items
    }

    private static func isApp(_ n: FileNode) -> Bool {
        n.flags.contains(.package) && n.fileExtension == "app"
    }

    private static func layoutChildren(of node: FileNode, in rect: CGRect, depth: Int, colorIndex: Int?,
                                       category: FileCategory?, parent: Int, estimate: Int64? = nil,
                                       into items: inout [TreemapItem]) {
        guard rect.width >= 2, rect.height >= 2 else { return }
        // While a folder is being scanned, only its finished items are drawn (in the order they
        // finished); everything else is one "still scanning" block.
        let live = node.flags.contains(.scanning)
        var kids: [FileNode] = []
        var free: [FileNode] = []
        var total: Int64 = 0
        var unfinished = 0
        for c in node.children where !c.flags.contains(.excluded) && c.displaySize > 0 {
            if c.kind == .freeSpace {
                free.append(c)
            } else if live && c.flags.contains(.scanning) {
                unfinished += 1
            } else {
                kids.append(c)
                total += c.displaySize
            }
        }
        var pending: Int64 = 0
        if live {
            let soFar = node.usedDisplaySize
            pending = max(0, (node.isRoot ? max(soFar, estimate ?? 0) : soFar) - total)
        }
        let freeTotal = free.reduce(Int64(0)) { $0 + $1.displaySize }
        let grand = total + pending + freeTotal
        guard grand > 0 else { return }

        // Items too small to draw are lumped into one cell. Children are normally largest first,
        // but not in a folder that's still scanning, so check each one.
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

        // Order: folders and files, small items, still scanning, free space.
        var values = shown.map { Double($0.displaySize) }
        let aggIndex = aggCount > 0 ? values.count : -1
        if aggCount > 0 { values.append(Double(aggSize)) }
        let pendingIndex = pending > 0 ? values.count : -1
        if pending > 0 { values.append(Double(pending)) }
        let freeStart = values.count
        values += free.map { Double($0.displaySize) }

        let rects = split(values, pseudoFrom: pendingIndex >= 0 ? pendingIndex : freeStart, in: rect)
        for (i, raw) in rects.enumerated() {
            let r = align(raw).insetBy(dx: gap, dy: gap)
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
                item.aggregateCount = unfinished
                item.aggregateSize = pending
                item.parent = parent
                items.append(item)
                continue
            }
            if i >= freeStart {
                var item = TreemapItem(kind: .freeSpace, node: free[i - freeStart], rect: r, depth: depth, colorIndex: ci, category: .other)
                item.parent = parent
                items.append(item)
                continue
            }

            let child = shown[i]
            switch child.kind {
            case .freeSpace:
                break  // handled above
            case .file:
                var item = TreemapItem(kind: .file, node: child, rect: r, depth: depth, colorIndex: ci,
                                       category: category ?? FileCategory.of(child.fileExtension))
                item.parent = parent
                items.append(item)
            case .directory:
                let cat: FileCategory? = category ?? (isApp(child) ? .application : nil)
                let idx = items.count
                let canExpand = r.width >= 22 && r.height >= headerHeight + 8
                var item = TreemapItem(kind: .directory, node: child, rect: r, depth: depth, colorIndex: ci, category: cat ?? .other)
                item.parent = parent
                item.expanded = canExpand
                items.append(item)
                if canExpand {
                    let inner = CGRect(x: r.minX + padding, y: r.minY + headerHeight,
                                       width: r.width - 2 * padding, height: r.height - headerHeight - padding)
                    layoutChildren(of: child, in: inner, depth: depth + 1, colorIndex: ci,
                                   category: cat, parent: idx, into: &items)
                }
            }
        }
    }

    /// Lays out `values[..<pseudoFrom]` (real items) on the left in columns, and the rest ("still
    /// scanning", free space) stacked in one column on the right. Column widths depend only on
    /// their own contents, so items appended during a scan never move the columns before them.
    /// A tall rect is turned sideways: rows from the top, the pseudo items along the bottom.
    static func split(_ values: [Double], pseudoFrom: Int, in rect: CGRect) -> [CGRect] {
        guard pseudoFrom < values.count else { return squarify(values, in: rect) }
        let real = Array(values[..<pseudoFrom]), pseudo = Array(values[pseudoFrom...])
        let realSum = real.reduce(0, +), pseudoSum = pseudo.reduce(0, +)
        guard realSum + pseudoSum > 0 else { return [CGRect](repeating: .zero, count: values.count) }
        let wide = rect.width >= rect.height
        let frac = CGFloat(realSum / (realSum + pseudoSum))
        let (main, side) = wide
            ? rect.divided(atDistance: rect.width * frac, from: .minXEdge)
            : rect.divided(atDistance: rect.height * frac, from: .minYEdge)
        var rects = squarify(real, in: main, strips: wide ? .columns : .rows)
        // Stack the pseudo items: top to bottom in a right-hand column (or left to right along the bottom).
        var offset: CGFloat = 0
        for v in pseudo {
            let f = pseudoSum > 0 ? CGFloat(v / pseudoSum) : 0
            if wide {
                rects.append(CGRect(x: side.minX, y: side.minY + offset, width: side.width, height: side.height * f))
                offset += side.height * f
            } else {
                rects.append(CGRect(x: side.minX + offset, y: side.minY, width: side.width * f, height: side.height))
                offset += side.width * f
            }
        }
        return rects
    }

    /// Snap to whole points so edges stay crisp.
    private static func align(_ r: CGRect) -> CGRect {
        let x0 = r.minX.rounded(), y0 = r.minY.rounded()
        let x1 = r.maxX.rounded(), y1 = r.maxY.rounded()
        return CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
    }

    enum Strips { case columns, rows }

    /// Squarified treemap (Bruls, Huizing, van Wijk). Best with `values` sorted descending.
    /// With `strips`, every strip is a column (filling from the left) or a row (from the top)
    /// instead of whichever suits the remaining space, so appending items never moves the strips
    /// before them.
    static func squarify(_ values: [Double], in rect: CGRect, strips: Strips? = nil) -> [CGRect] {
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
            let useColumn = strips.map { $0 == .columns } ?? (w >= h)
            let side = useColumn ? h : w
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
            if useColumn {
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
