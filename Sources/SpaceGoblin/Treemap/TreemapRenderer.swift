import AppKit

/// Renders a laid-out treemap into a bitmap. The view blits this image and draws
/// hover / selection highlights on top, so hovering never re-renders the map.
@MainActor
enum TreemapRenderer {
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

    private static func styles(dark: Bool, scale: CGFloat) -> TextStyles {
        let headerFont = NSFont.systemFont(ofSize: 11 * scale, weight: .semibold)
        let nameFont = NSFont.systemFont(ofSize: 11 * scale, weight: .medium)
        let sizeFont = NSFont.monospacedDigitSystemFont(ofSize: 10 * scale, weight: .regular)
        let primary = dark ? NSColor(white: 0.08, alpha: 0.88) : NSColor(white: 1, alpha: 0.96)
        let secondary = dark ? NSColor(white: 0.08, alpha: 0.55) : NSColor(white: 1, alpha: 0.72)
        return TextStyles(
            header: [.font: headerFont, .foregroundColor: primary, .paragraphStyle: leftPara],
            headerSize: [.font: sizeFont, .foregroundColor: secondary, .paragraphStyle: rightPara],
            name: [.font: nameFont, .foregroundColor: primary, .paragraphStyle: centerPara],
            size: [.font: sizeFont, .foregroundColor: secondary, .paragraphStyle: centerPara]
        )
    }

    /// The style of the map being drawn (set by `render`).
    private static var style = TreemapStyle()
    private static var textCache: [CGFloat: (dark: TextStyles, light: TextStyles)] = [:]
    private static var darkText = styles(dark: true, scale: 1)
    private static var lightText = styles(dark: false, scale: 1)
    /// Line height and size thresholds grow with the text.
    private static var k: CGFloat { style.textScale }
    private static var lineH: CGFloat { (14 * k).rounded() }

    private static func use(_ s: TreemapStyle) {
        style = s
        if textCache[s.textScale] == nil {
            textCache[s.textScale] = (styles(dark: true, scale: s.textScale), styles(dark: false, scale: s.textScale))
        }
        darkText = textCache[s.textScale]!.dark
        lightText = textCache[s.textScale]!.light
    }

    /// Corner radius for folders at the top level (one point rounder), deeper folders, and the
    /// smaller shapes, all following the Corner Rounding setting.
    private static func folderRadius(_ depth: Int) -> CGFloat {
        style.cornerRadius == 0 ? 0 : style.cornerRadius + (depth == 0 ? 1 : 0)
    }
    private static var blockRadius: CGFloat { style.cornerRadius == 0 ? 0 : style.cornerRadius + 1 }
    private static var smallRadius: CGFloat { max(0, style.cornerRadius - 1) }
    private static var fileRadius: CGFloat { style.cornerRadius / 2 }

    /// `settled`: per item, whether everything in it has been read. Items that aren't (during a
    /// scan, or after one was stopped) are drawn muted: desaturated and a little darker, so they
    /// read as provisional, and each turns full color as soon as it's done.
    static func render(items: [TreemapItem], size: CGSize, scale: CGFloat, mode: ColorMode, settled: [Bool]? = nil,
                       style: TreemapStyle = TreemapStyle()) -> CGImage? {
        use(style)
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
        let rad = max(0, min(radius, r.width / 2, r.height / 2))
        if rad == 0 { return CGPath(rect: r, transform: nil) }
        return CGPath(roundedRect: r, cornerWidth: rad, cornerHeight: rad, transform: nil)
    }

    private static func draw(_ item: TreemapItem, in ctx: CGContext, mode: ColorMode, muted: Bool) {
        let r = item.rect
        switch item.kind {
        case .directory:
            // A folder with nothing downloaded in it (online-only), like an online-only file.
            let online = item.node.isOnlineOnly
            let dotted = online && style.onlineLook == .dotted
            var fill = Palette.directoryFill(colorIndex: item.colorIndex, depth: item.depth, mode: mode).muted(muted)
            if dotted { fill = fill.mix(Palette.background, 0.3) }
            let rad = folderRadius(item.depth)
            let path = roundedPath(r, radius: rad)
            ctx.addPath(path)
            ctx.setFillColor(fill.cg())
            ctx.fillPath()
            if online && !dotted && r.width >= 4 && r.height >= 4 { drawOnlineStripes(in: r, clip: path, fill: fill, ctx: ctx) }
            if r.width > 3 && r.height > 3 {
                ctx.addPath(roundedPath(r.insetBy(dx: 0.5, dy: 0.5), radius: rad - 0.5))
                if dotted {
                    strokeDotted(fill, ctx: ctx)
                } else {
                    ctx.setStrokeColor(fill.mix(.black, 0.28).cg())
                    ctx.setLineWidth(1)
                    ctx.strokePath()
                }
            }
            if item.expanded {
                // Subtle inset area behind children.
                let pad = style.nestedPadding
                let top = item.hasHeader ? style.headerHeight : pad
                let inner = CGRect(x: r.minX + pad - 1, y: r.minY + top - 1,
                                   width: r.width - 2 * pad + 2, height: r.height - top - pad + 2)
                if pad >= 1 && inner.width > 2 && inner.height > 2 {
                    ctx.addPath(roundedPath(inner, radius: smallRadius))
                    ctx.setFillColor(fill.mix(.black, 0.12).cg())
                    ctx.fillPath()
                }
            }
            if item.hasHeader && item.ellipsisHeader && r.width >= 18 * k && r.height >= 13 * k {
                // The first level whose names are hidden: "…", so it's clear there's more inside.
                drawHeader(name: "…", amount: "", in: r, fill: fill)
            } else if item.hasHeader && !item.ellipsisHeader && r.width >= 26 * k && r.height >= 13 * k {
                let amount = style.sizeBy == .items ? Fmt.files(item.node.displayCount) : Fmt.size(item.node.displaySize)
                drawHeader(name: item.label, amount: amount, in: r, fill: fill)
            }

        case .file:
            // Online-only (not downloaded): hatched, or faded with a dotted outline, so it doesn't
            // read as space taken on disk.
            let online = item.node.isOnlineOnly
            let dotted = online && style.onlineLook == .dotted
            var fill = Palette.fileFill(colorIndex: item.colorIndex, category: style.fileTypes.rgb(item.category), mode: mode).muted(muted)
            if dotted { fill = fill.mix(Palette.background, 0.3) }
            if r.width >= 14 && r.height >= 14 {
                // Packages shown as files get no folded corner, so they read differently from files.
                let isPackage = item.node.flags.contains(.package)
                let f = isPackage ? 0 : min(30, r.width * 0.3, r.height * 0.3, max(9, min(r.width, r.height) * 0.12)).rounded()
                let doc = CGMutablePath()
                let c = min(fileRadius, r.width / 4, r.height / 4)
                doc.move(to: CGPoint(x: r.minX + c, y: r.minY))
                if isPackage {
                    doc.addLine(to: CGPoint(x: r.maxX - c, y: r.minY))
                    doc.addQuadCurve(to: CGPoint(x: r.maxX, y: r.minY + c), control: CGPoint(x: r.maxX, y: r.minY))
                } else {
                    doc.addLine(to: CGPoint(x: r.maxX - f, y: r.minY))
                    doc.addLine(to: CGPoint(x: r.maxX, y: r.minY + f))
                }
                doc.addLine(to: CGPoint(x: r.maxX, y: r.maxY - c))
                doc.addQuadCurve(to: CGPoint(x: r.maxX - c, y: r.maxY), control: CGPoint(x: r.maxX, y: r.maxY))
                doc.addLine(to: CGPoint(x: r.minX + c, y: r.maxY))
                doc.addQuadCurve(to: CGPoint(x: r.minX, y: r.maxY - c), control: CGPoint(x: r.minX, y: r.maxY))
                doc.addLine(to: CGPoint(x: r.minX, y: r.minY + c))
                doc.addQuadCurve(to: CGPoint(x: r.minX + c, y: r.minY), control: CGPoint(x: r.minX, y: r.minY))
                doc.closeSubpath()
                ctx.addPath(doc)
                ctx.setFillColor(fill.cg())
                ctx.fillPath()
                if online && !dotted { drawOnlineStripes(in: r, clip: doc, fill: fill, ctx: ctx) }
                ctx.addPath(doc)
                if dotted {
                    strokeDotted(fill, ctx: ctx)
                } else {
                    ctx.setStrokeColor(fill.mix(.black, 0.3).cg())
                    ctx.setLineWidth(0.75)
                    ctx.strokePath()
                }

                if !isPackage {
                    let fold = CGMutablePath()
                    fold.move(to: CGPoint(x: r.maxX - f, y: r.minY))
                    fold.addLine(to: CGPoint(x: r.maxX - f, y: r.minY + f - 1))
                    fold.addQuadCurve(to: CGPoint(x: r.maxX - f + 1, y: r.minY + f), control: CGPoint(x: r.maxX - f, y: r.minY + f))
                    fold.addLine(to: CGPoint(x: r.maxX, y: r.minY + f))
                    fold.closeSubpath()
                    ctx.addPath(fold)
                    ctx.setFillColor(fill.mix(.black, 0.16).cg())
                    ctx.fillPath()
                }
            } else {
                ctx.setFillColor(fill.cg())
                ctx.fill(r)
                if online && r.width >= 4 && r.height >= 4 {
                    if dotted {
                        ctx.addRect(r.insetBy(dx: 0.5, dy: 0.5))
                        strokeDotted(fill, ctx: ctx)
                    } else {
                        drawOnlineStripes(in: r, clip: CGPath(rect: r, transform: nil), fill: fill, ctx: ctx)
                    }
                }
            }
            if style.showFileNames && r.width >= 30 * k && r.height >= 15 * k {
                let t = fill.prefersDarkText ? darkText : lightText
                let showSize = r.height >= 34 * k && r.width >= 40 * k
                let y = r.midY - (showSize ? lineH : lineH / 2)
                (item.node.name as NSString).draw(in: CGRect(x: r.minX + 4, y: y, width: r.width - 8, height: lineH), withAttributes: t.name)
                if showSize {
                    (Fmt.size(item.node.displaySize) as NSString).draw(in: CGRect(x: r.minX + 4, y: y + lineH, width: r.width - 8, height: lineH), withAttributes: t.size)
                }
            }

        case .aggregate:
            // All online-only: hatched, or faded with a dotted outline, like the items in it.
            let online = item.aggregateOnline
            let dotted = online && style.onlineLook == .dotted
            var base: RGB = (mode == .folder
                ? Palette.directoryFill(colorIndex: item.colorIndex, depth: item.depth + 1, mode: mode)
                : Palette.folderGray.mix(.white, 0.25)).muted(muted)
            if dotted { base = base.mix(Palette.background, 0.3) }
            let path = roundedPath(r, radius: smallRadius)
            ctx.addPath(path)
            ctx.setFillColor(base.cg())
            ctx.fillPath()
            if online && !dotted && r.width >= 4 && r.height >= 4 { drawOnlineStripes(in: r, clip: path, fill: base, ctx: ctx) }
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
            ctx.addPath(roundedPath(r.insetBy(dx: 0.5, dy: 0.5), radius: smallRadius - 0.5))
            if dotted {
                strokeDotted(base, ctx: ctx)
            } else {
                ctx.setStrokeColor(base.mix(.black, 0.3).cg())
                ctx.setLineWidth(1)
                ctx.strokePath()
            }
            if !style.showFileNames {
            } else if r.width >= 56 * k && r.height >= 30 * k {
                drawPill(lines: ["\(Fmt.count(item.aggregateCount)) items", Fmt.size(item.aggregateSize)], in: r, ctx: ctx)
            } else if r.width >= 56 * k && r.height >= 16 * k {
                drawPill(lines: ["\(Fmt.count(item.aggregateCount)) items"], in: r, ctx: ctx)
            }

        case .freeSpace:
            let path = roundedPath(r, radius: blockRadius)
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
            ctx.addPath(roundedPath(r.insetBy(dx: 0.5, dy: 0.5), radius: blockRadius - 0.5))
            ctx.setStrokeColor(RGB.white.cg(0.14))
            ctx.setLineWidth(1)
            ctx.setLineDash(phase: 0, lengths: [4, 3])
            ctx.strokePath()
            ctx.setLineDash(phase: 0, lengths: [])
            if style.showFileNames && r.width >= 60 * k && r.height >= 34 * k {
                let t = lightText
                let y = r.midY - lineH
                ("Free Space" as NSString).draw(in: CGRect(x: r.minX + 4, y: y, width: r.width - 8, height: lineH), withAttributes: t.name)
                (Fmt.size(item.node.displaySize) as NSString).draw(in: CGRect(x: r.minX + 4, y: y + lineH, width: r.width - 8, height: lineH), withAttributes: t.size)
            }

        case .unaccounted:
            // Space in use that the scan couldn't see: dark, cross-hatched.
            let path = roundedPath(r, radius: blockRadius)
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
            ctx.addPath(roundedPath(r.insetBy(dx: 0.5, dy: 0.5), radius: blockRadius - 0.5))
            ctx.setStrokeColor(RGB.white.cg(0.14))
            ctx.setLineWidth(1)
            ctx.strokePath()
            if !style.showFileNames {
            } else if r.width >= 90 * k && r.height >= 34 * k {
                drawPill(lines: ["Unreadable & system", Fmt.size(item.node.displaySize)], in: r, ctx: ctx)
            } else if r.width >= 60 * k && r.height >= 18 * k {
                drawPill(lines: [Fmt.size(item.node.displaySize)], in: r, ctx: ctx)
            }

        case .unscanned:
            let path = roundedPath(r, radius: blockRadius)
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
            ctx.addPath(roundedPath(r.insetBy(dx: 0.5, dy: 0.5), radius: blockRadius - 0.5))
            ctx.setStrokeColor(RGB.white.cg(0.1))
            ctx.setLineWidth(1)
            ctx.setLineDash(phase: 0, lengths: [2, 4])
            ctx.strokePath()
            ctx.setLineDash(phase: 0, lengths: [])
            if style.showFileNames && r.width >= 80 * k && r.height >= 34 * k {
                drawPill(lines: ["Still scanning", "≈ " + Fmt.size(item.size)], in: r, ctx: ctx)
            }
        }
    }

    /// Strokes the current path with the dotted outline of online-only items (Dotted Outline).
    private static func strokeDotted(_ fill: RGB, ctx: CGContext) {
        ctx.setStrokeColor(fill.mix(.white, 0.6).cg(0.9))
        ctx.setLineWidth(1.25)
        ctx.setLineCap(.round)
        ctx.setLineDash(phase: 0, lengths: [0.01, 3])
        ctx.strokePath()
        ctx.setLineDash(phase: 0, lengths: [])
        ctx.setLineCap(.butt)
    }

    /// Diagonal stripes over an online-only file or folder's box (Hatched).
    private static func drawOnlineStripes(in r: CGRect, clip: CGPath, fill: RGB, ctx: CGContext) {
        ctx.saveGState()
        ctx.addPath(clip)
        ctx.clip()
        let stripes = CGMutablePath()
        var s = r.minX - r.height
        while s < r.maxX {
            stripes.move(to: CGPoint(x: s, y: r.maxY))
            stripes.addLine(to: CGPoint(x: s + r.height, y: r.minY))
            s += 7
        }
        ctx.addPath(stripes)
        ctx.setStrokeColor(fill.mix(.black, 0.13).cg())
        ctx.setLineWidth(2)
        ctx.strokePath()
        ctx.restoreGState()
    }

    private static func drawHeader(name: String, amount: String, in r: CGRect, fill: RGB) {
        let t = fill.prefersDarkText ? darkText : lightText
        let textRect = CGRect(x: r.minX + 6, y: r.minY + 2 * k, width: r.width - 12, height: lineH)
        var nameRect = textRect
        if !amount.isEmpty && r.width > 110 * k {
            let sizeStr = amount as NSString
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
        let h = CGFloat(lines.count) * lineH + 6
        let pill = CGRect(x: r.midX - w / 2, y: r.midY - h / 2, width: w, height: h)
        ctx.addPath(roundedPath(pill, radius: min(7, h / 2)))
        ctx.setFillColor(RGB.black.cg(0.45))
        ctx.fillPath()
        for (i, s) in lines.enumerated() {
            (s as NSString).draw(in: CGRect(x: pill.minX + 4, y: pill.minY + 3 + CGFloat(i) * lineH, width: pill.width - 8, height: lineH),
                                 withAttributes: i == 0 ? t.name : t.size)
        }
    }
}
