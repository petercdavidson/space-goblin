import CoreGraphics
import Foundation

struct TreemapItem {
    enum Kind: UInt8 {
        case directory
        case file
        /// Many items too small to draw individually, lumped together.
        case aggregate
        case freeSpace
        /// The part of a disk a live scan hasn't reached yet.
        case unscanned
    }

    let kind: Kind
    /// The item itself, or for `.aggregate` the directory that contains the small items.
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

    var size: Int64 { kind == .aggregate ? aggregateSize : node.displaySize }
}

enum TreemapLayout {
    static let headerHeight: CGFloat = 17
    static let padding: CGFloat = 3
    static let gap: CGFloat = 1
    /// Items whose area would be smaller than this (in points²) are lumped into an aggregate cell.
    static let minArea: Double = 81

    static func build(root: FileNode, bounds: CGRect) -> [TreemapItem] {
        var items: [TreemapItem] = []
        items.reserveCapacity(2048)
        let inherited: FileCategory? = isApp(root) ? .application : nil
        layoutChildren(of: root, in: bounds.insetBy(dx: 2, dy: 2), depth: 0, colorIndex: nil,
                       category: inherited, parent: -1, into: &items)
        return items
    }

    private static func isApp(_ n: FileNode) -> Bool {
        n.flags.contains(.package) && n.fileExtension == "app"
    }

    private static func layoutChildren(of node: FileNode, in rect: CGRect, depth: Int, colorIndex: Int?,
                                       category: FileCategory?, parent: Int, into items: inout [TreemapItem]) {
        guard rect.width >= 2, rect.height >= 2 else { return }
        var kids: [FileNode] = []
        var total: Int64 = 0
        for c in node.children where !c.flags.contains(.excluded) && c.displaySize > 0 {
            kids.append(c)
            total += c.displaySize
        }
        guard total > 0 else { return }
        // Children are sorted largest first by applyFilters; keep that invariant here too.
        let scale = Double(rect.width * rect.height) / Double(total)
        var cut = kids.count
        for (i, k) in kids.enumerated() where Double(k.displaySize) * scale < minArea {
            cut = i
            break
        }
        if kids.count - cut <= 1 { cut = kids.count }

        var values = kids[..<cut].map { Double($0.displaySize) }
        var aggSize: Int64 = 0
        if cut < kids.count {
            for k in kids[cut...] { aggSize += k.displaySize }
            values.append(Double(aggSize))
        }

        let rects = squarify(values, in: rect)
        for (i, raw) in rects.enumerated() {
            let r = align(raw).insetBy(dx: gap, dy: gap)
            guard r.width >= 1, r.height >= 1 else { continue }
            let ci = colorIndex ?? (i % Palette.bases.count)

            if i == cut {
                var item = TreemapItem(kind: .aggregate, node: node, rect: r, depth: depth, colorIndex: ci, category: category ?? .other)
                item.aggregateCount = kids.count - cut
                item.aggregateSize = aggSize
                item.parent = parent
                items.append(item)
                continue
            }

            let child = kids[i]
            switch child.kind {
            case .freeSpace, .unscanned:
                var item = TreemapItem(kind: child.kind == .freeSpace ? .freeSpace : .unscanned, node: child, rect: r,
                                       depth: depth, colorIndex: ci, category: .other)
                item.parent = parent
                items.append(item)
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

    /// Snap to whole points so edges stay crisp.
    private static func align(_ r: CGRect) -> CGRect {
        let x0 = r.minX.rounded(), y0 = r.minY.rounded()
        let x1 = r.maxX.rounded(), y1 = r.maxY.rounded()
        return CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
    }

    /// Squarified treemap (Bruls, Huizing, van Wijk). `values` must be sorted descending.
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
