import AppKit

/// Renders a laid-out treemap into a bitmap. The view blits this image and draws
/// hover / selection highlights on top, so hovering never re-renders the map.
@MainActor
enum TreemapRenderer {
    private static let headerFont = NSFont.systemFont(ofSize: 11, weight: .semibold)
    private static let nameFont = NSFont.systemFont(ofSize: 11, weight: .medium)
    private static let sizeFont = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .regular)

    private static func paragraph(_ align: NSTextAlignment) -> NSParagraphStyle {
        let p = NSMutableParagraphStyle()
        p.alignment = align
        p.lineBreakMode = .byTruncatingTail
        return p
    }

    private static let leftPara = paragraph(.left)
    private static let rightPara = paragraph(.right)
    private static let centerPara = paragraph(.center)

    private struct TextStyles {
        let header: [NSAttributedString.Key: Any]
        let headerSize: [NSAttributedString.Key: Any]
        let name: [NSAttributedString.Key: Any]
        let size: [NSAttributedString.Key: Any]
    }

    private static func styles(dark: Bool) -> TextStyles {
        let primary = dark ? NSColor(white: 0.08, alpha: 0.88) : NSColor(white: 1, alpha: 0.96)
        let secondary = dark ? NSColor(white: 0.08, alpha: 0.55) : NSColor(white: 1, alpha: 0.72)
        return TextStyles(
            header: [.font: headerFont, .foregroundColor: primary, .paragraphStyle: leftPara],
            headerSize: [.font: sizeFont, .foregroundColor: secondary, .paragraphStyle: rightPara],
            name: [.font: nameFont, .foregroundColor: primary, .paragraphStyle: centerPara],
            size: [.font: sizeFont, .foregroundColor: secondary, .paragraphStyle: centerPara]
        )
    }

    private static let darkText = styles(dark: true)
    private static let lightText = styles(dark: false)

    /// `settled`: per item, whether everything in it has been read. Items that aren't (during a
    /// scan, or after one was stopped) are drawn muted: desaturated and a little darker, so they
    /// read as provisional, and each turns full color as soon as it's done.
    static func render(items: [TreemapItem], size: CGSize, scale: CGFloat, mode: ColorMode, settled: [Bool]? = nil) -> CGImage? {
        let pw = Int((size.width * scale).rounded()), ph = Int((size.height * scale).rounded())
        guard pw > 0, ph > 0,
              let ctx = CGContext(data: nil, width: pw, height: ph, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return nil }

        // Flip into a top-left origin coordinate space measured in points.
        ctx.translateBy(x: 0, y: CGFloat(ph))
        ctx.scaleBy(x: scale, y: -scale)
        ctx.setFillColor(Palette.background.cg())
        ctx.fill(CGRect(origin: .zero, size: size))

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
        for (i, item) in items.enumerated() {
            draw(item, in: ctx, mode: mode, muted: settled.map { !$0[i] } ?? false)
        }
        NSGraphicsContext.restoreGraphicsState()
        return ctx.makeImage()
    }

    private static func roundedPath(_ r: CGRect, radius: CGFloat) -> CGPath {
        let rad = min(radius, r.width / 2, r.height / 2)
        return CGPath(roundedRect: r, cornerWidth: rad, cornerHeight: rad, transform: nil)
    }

    private static func draw(_ item: TreemapItem, in ctx: CGContext, mode: ColorMode, muted: Bool) {
        let r = item.rect
        switch item.kind {
        case .directory:
            let fill = Palette.directoryFill(colorIndex: item.colorIndex, depth: item.depth, mode: mode).muted(muted)
            let path = roundedPath(r, radius: item.depth == 0 ? 5 : 4)
            ctx.addPath(path)
            ctx.setFillColor(fill.cg())
            ctx.fillPath()
            if r.width > 3 && r.height > 3 {
                ctx.addPath(roundedPath(r.insetBy(dx: 0.5, dy: 0.5), radius: item.depth == 0 ? 4.5 : 3.5))
                ctx.setStrokeColor(fill.mix(.black, 0.28).cg())
                ctx.setLineWidth(1)
                ctx.strokePath()
            }
            if item.expanded {
                // Subtle inset area behind children.
                let inner = CGRect(x: r.minX + TreemapLayout.padding - 1, y: r.minY + TreemapLayout.headerHeight - 1,
                                   width: r.width - 2 * TreemapLayout.padding + 2,
                                   height: r.height - TreemapLayout.headerHeight - TreemapLayout.padding + 2)
                if inner.width > 2 && inner.height > 2 {
                    ctx.addPath(roundedPath(inner, radius: 3))
                    ctx.setFillColor(fill.mix(.black, 0.12).cg())
                    ctx.fillPath()
                }
            }
            if r.width >= 26 && r.height >= 13 {
                drawHeader(name: item.node.name, size: item.node.displaySize, in: r, fill: fill)
            }

        case .file:
            let fill = Palette.fileFill(colorIndex: item.colorIndex, category: item.category, mode: mode).muted(muted)
            if r.width >= 14 && r.height >= 14 {
                let f = min(30, r.width * 0.3, r.height * 0.3, max(9, min(r.width, r.height) * 0.12)).rounded()
                let doc = CGMutablePath()
                doc.move(to: CGPoint(x: r.minX + 2, y: r.minY))
                doc.addLine(to: CGPoint(x: r.maxX - f, y: r.minY))
                doc.addLine(to: CGPoint(x: r.maxX, y: r.minY + f))
                doc.addLine(to: CGPoint(x: r.maxX, y: r.maxY - 2))
                doc.addQuadCurve(to: CGPoint(x: r.maxX - 2, y: r.maxY), control: CGPoint(x: r.maxX, y: r.maxY))
                doc.addLine(to: CGPoint(x: r.minX + 2, y: r.maxY))
                doc.addQuadCurve(to: CGPoint(x: r.minX, y: r.maxY - 2), control: CGPoint(x: r.minX, y: r.maxY))
                doc.addLine(to: CGPoint(x: r.minX, y: r.minY + 2))
                doc.addQuadCurve(to: CGPoint(x: r.minX + 2, y: r.minY), control: CGPoint(x: r.minX, y: r.minY))
                doc.closeSubpath()
                ctx.addPath(doc)
                ctx.setFillColor(fill.cg())
                ctx.fillPath()
                ctx.addPath(doc)
                ctx.setStrokeColor(fill.mix(.black, 0.3).cg())
                ctx.setLineWidth(0.75)
                ctx.strokePath()

                let fold = CGMutablePath()
                fold.move(to: CGPoint(x: r.maxX - f, y: r.minY))
                fold.addLine(to: CGPoint(x: r.maxX - f, y: r.minY + f - 1))
                fold.addQuadCurve(to: CGPoint(x: r.maxX - f + 1, y: r.minY + f), control: CGPoint(x: r.maxX - f, y: r.minY + f))
                fold.addLine(to: CGPoint(x: r.maxX, y: r.minY + f))
                fold.closeSubpath()
                ctx.addPath(fold)
                ctx.setFillColor(fill.mix(.black, 0.16).cg())
                ctx.fillPath()
            } else {
                ctx.setFillColor(fill.cg())
                ctx.fill(r)
            }
            if r.width >= 30 && r.height >= 15 {
                let t = fill.prefersDarkText ? darkText : lightText
                let showSize = r.height >= 34 && r.width >= 40
                let lineH: CGFloat = 14
                let y = r.midY - (showSize ? lineH : lineH / 2)
                (item.node.name as NSString).draw(in: CGRect(x: r.minX + 4, y: y, width: r.width - 8, height: lineH), withAttributes: t.name)
                if showSize {
                    (Fmt.size(item.node.displaySize) as NSString).draw(in: CGRect(x: r.minX + 4, y: y + lineH, width: r.width - 8, height: lineH), withAttributes: t.size)
                }
            }

        case .aggregate:
            let base: RGB = (mode == .folder
                ? Palette.directoryFill(colorIndex: item.colorIndex, depth: item.depth + 1, mode: mode)
                : Palette.folderGray.mix(.white, 0.25)).muted(muted)
            let path = roundedPath(r, radius: 3)
            ctx.addPath(path)
            ctx.setFillColor(base.cg())
            ctx.fillPath()
            // Fine grid conveys "lots of tiny things".
            let n = max(1, item.aggregateCount)
            let cell = min(10, max(3, (Double(r.width * r.height) / Double(n)).squareRoot()))
            ctx.saveGState()
            ctx.addPath(path)
            ctx.clip()
            let grid = CGMutablePath()
            var x = r.minX + CGFloat(cell)
            while x < r.maxX { grid.move(to: CGPoint(x: x, y: r.minY)); grid.addLine(to: CGPoint(x: x, y: r.maxY)); x += CGFloat(cell) }
            var y = r.minY + CGFloat(cell)
            while y < r.maxY { grid.move(to: CGPoint(x: r.minX, y: y)); grid.addLine(to: CGPoint(x: r.maxX, y: y)); y += CGFloat(cell) }
            ctx.addPath(grid)
            ctx.setStrokeColor(base.mix(.black, 0.35).cg(0.55))
            ctx.setLineWidth(0.5)
            ctx.strokePath()
            ctx.restoreGState()
            ctx.addPath(roundedPath(r.insetBy(dx: 0.5, dy: 0.5), radius: 2.5))
            ctx.setStrokeColor(base.mix(.black, 0.3).cg())
            ctx.setLineWidth(1)
            ctx.strokePath()
            if r.width >= 56 && r.height >= 30 {
                drawPill(lines: ["\(Fmt.count(item.aggregateCount)) items", Fmt.size(item.aggregateSize)], in: r, ctx: ctx)
            } else if r.width >= 56 && r.height >= 16 {
                drawPill(lines: ["\(Fmt.count(item.aggregateCount)) items"], in: r, ctx: ctx)
            }

        case .freeSpace:
            let path = roundedPath(r, radius: 5)
            ctx.addPath(path)
            ctx.setFillColor(Palette.freeSpace.cg())
            ctx.fillPath()
            ctx.saveGState()
            ctx.addPath(path)
            ctx.clip()
            let stripes = CGMutablePath()
            var s = r.minX - r.height
            while s < r.maxX {
                stripes.move(to: CGPoint(x: s, y: r.maxY))
                stripes.addLine(to: CGPoint(x: s + r.height, y: r.minY))
                s += 9
            }
            ctx.addPath(stripes)
            ctx.setStrokeColor(RGB.white.cg(0.05))
            ctx.setLineWidth(3)
            ctx.strokePath()
            ctx.restoreGState()
            ctx.addPath(roundedPath(r.insetBy(dx: 0.5, dy: 0.5), radius: 4.5))
            ctx.setStrokeColor(RGB.white.cg(0.14))
            ctx.setLineWidth(1)
            ctx.setLineDash(phase: 0, lengths: [4, 3])
            ctx.strokePath()
            ctx.setLineDash(phase: 0, lengths: [])
            if r.width >= 60 && r.height >= 34 {
                let t = lightText
                let y = r.midY - 14
                ("Free Space" as NSString).draw(in: CGRect(x: r.minX + 4, y: y, width: r.width - 8, height: 14), withAttributes: t.name)
                (Fmt.size(item.node.displaySize) as NSString).draw(in: CGRect(x: r.minX + 4, y: y + 14, width: r.width - 8, height: 14), withAttributes: t.size)
            }

        case .unaccounted:
            // Space in use that the scan couldn't see: dark, cross-hatched.
            let path = roundedPath(r, radius: 5)
            ctx.addPath(path)
            ctx.setFillColor(Palette.unaccounted.cg())
            ctx.fillPath()
            ctx.saveGState()
            ctx.addPath(path)
            ctx.clip()
            let hatch = CGMutablePath()
            var s = r.minX - r.height
            while s < r.maxX {
                hatch.move(to: CGPoint(x: s, y: r.maxY)); hatch.addLine(to: CGPoint(x: s + r.height, y: r.minY))
                hatch.move(to: CGPoint(x: s, y: r.minY)); hatch.addLine(to: CGPoint(x: s + r.height, y: r.maxY))
                s += 12
            }
            ctx.addPath(hatch)
            ctx.setStrokeColor(RGB.white.cg(0.06))
            ctx.setLineWidth(1)
            ctx.strokePath()
            ctx.restoreGState()
            ctx.addPath(roundedPath(r.insetBy(dx: 0.5, dy: 0.5), radius: 4.5))
            ctx.setStrokeColor(RGB.white.cg(0.14))
            ctx.setLineWidth(1)
            ctx.strokePath()
            if r.width >= 90 && r.height >= 34 {
                drawPill(lines: ["Unreadable & system", Fmt.size(item.node.displaySize)], in: r, ctx: ctx)
            } else if r.width >= 60 && r.height >= 18 {
                drawPill(lines: [Fmt.size(item.node.displaySize)], in: r, ctx: ctx)
            }

        case .unscanned:
            let path = roundedPath(r, radius: 5)
            ctx.addPath(path)
            ctx.setFillColor(Palette.unscanned.cg())
            ctx.fillPath()
            // A sparse dot grid: space that's there but not mapped yet.
            ctx.saveGState()
            ctx.addPath(path)
            ctx.clip()
            ctx.setFillColor(RGB.white.cg(0.07))
            var y = r.minY + 6
            while y < r.maxY {
                var x = r.minX + 6
                while x < r.maxX {
                    ctx.fill(CGRect(x: x - 1, y: y - 1, width: 2, height: 2))
                    x += 12
                }
                y += 12
            }
            ctx.restoreGState()
            ctx.addPath(roundedPath(r.insetBy(dx: 0.5, dy: 0.5), radius: 4.5))
            ctx.setStrokeColor(RGB.white.cg(0.1))
            ctx.setLineWidth(1)
            ctx.setLineDash(phase: 0, lengths: [2, 4])
            ctx.strokePath()
            ctx.setLineDash(phase: 0, lengths: [])
            if r.width >= 80 && r.height >= 34 {
                drawPill(lines: ["Still scanning", "≈ " + Fmt.size(item.size)], in: r, ctx: ctx)
            }
        }
    }

    private static func drawHeader(name: String, size: Int64, in r: CGRect, fill: RGB) {
        let t = fill.prefersDarkText ? darkText : lightText
        let textRect = CGRect(x: r.minX + 6, y: r.minY + 2, width: r.width - 12, height: 14)
        var nameRect = textRect
        if r.width > 110 {
            let sizeStr = Fmt.size(size) as NSString
            let sw = sizeStr.size(withAttributes: t.headerSize).width
            let nw = (name as NSString).size(withAttributes: t.header).width
            if nw + sw + 14 <= textRect.width {
                sizeStr.draw(in: textRect.offsetBy(dx: 0, dy: 1), withAttributes: t.headerSize)
                nameRect.size.width -= sw + 8
            }
        }
        (name as NSString).draw(in: nameRect, withAttributes: t.header)
    }

    private static func drawPill(lines: [String], in r: CGRect, ctx: CGContext) {
        let t = lightText
        let widths = lines.enumerated().map { i, s in
            (s as NSString).size(withAttributes: i == 0 ? t.name : t.size).width
        }
        let w = min(r.width - 8, (widths.max() ?? 0) + 16)
        let h = CGFloat(lines.count) * 14 + 6
        let pill = CGRect(x: r.midX - w / 2, y: r.midY - h / 2, width: w, height: h)
        ctx.addPath(roundedPath(pill, radius: 7))
        ctx.setFillColor(RGB.black.cg(0.45))
        ctx.fillPath()
        for (i, s) in lines.enumerated() {
            (s as NSString).draw(in: CGRect(x: pill.minX + 4, y: pill.minY + 3 + CGFloat(i) * 14, width: pill.width - 8, height: 14),
                                 withAttributes: i == 0 ? t.name : t.size)
        }
    }
}
