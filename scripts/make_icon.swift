// Renders the app icon (a stylised treemap) to a 1024x1024 PNG.
// Usage: swift scripts/make_icon.swift <output.png>
import AppKit

let size: CGFloat = 1024
let out = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "icon.png"

let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size), pixelsHigh: Int(size), bitsPerSample: 8,
                           samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                           bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
let ctx = NSGraphicsContext.current!.cgContext

func color(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: r, green: g, blue: b, alpha: a)
}

// macOS icon grid: 824pt body centred in 1024 with ~185pt corner radius.
let body = CGRect(x: 100, y: 100, width: 824, height: 824)
let bodyPath = CGPath(roundedRect: body, cornerWidth: 185, cornerHeight: 185, transform: nil)

ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -12), blur: 28, color: color(0, 0, 0, 0.35))
ctx.addPath(bodyPath)
ctx.setFillColor(color(0.10, 0.10, 0.12))
ctx.fillPath()
ctx.restoreGState()

ctx.saveGState()
ctx.addPath(bodyPath)
ctx.clip()
let grad = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: [color(0.17, 0.17, 0.20), color(0.07, 0.07, 0.09)] as CFArray, locations: [0, 1])!
ctx.drawLinearGradient(grad, start: CGPoint(x: 0, y: body.maxY), end: CGPoint(x: 0, y: body.minY), options: [])

let blue = (0.30, 0.53, 0.93), coral = (0.91, 0.40, 0.42), green = (0.27, 0.70, 0.46)
let purple = (0.60, 0.45, 0.92), amber = (0.88, 0.60, 0.24), teal = (0.20, 0.66, 0.68)

func block(_ c: (Double, Double, Double), _ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, lighten: CGFloat = 0) {
    // Coordinates in a 0...1 space inside the body, origin top-left.
    let inset: CGFloat = 70
    let area = body.insetBy(dx: inset, dy: inset)
    let gap: CGFloat = 14
    let r = CGRect(x: area.minX + x * area.width + gap / 2,
                   y: area.maxY - (y + h) * area.height + gap / 2,
                   width: w * area.width - gap, height: h * area.height - gap)
    let path = CGPath(roundedRect: r, cornerWidth: 26, cornerHeight: 26, transform: nil)
    let cr = CGFloat(c.0) + (1 - CGFloat(c.0)) * lighten
    let cg = CGFloat(c.1) + (1 - CGFloat(c.1)) * lighten
    let cb = CGFloat(c.2) + (1 - CGFloat(c.2)) * lighten
    ctx.saveGState()
    ctx.addPath(path)
    ctx.clip()
    let g = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
                       colors: [color(min(1, cr * 1.12), min(1, cg * 1.12), min(1, cb * 1.12)), color(cr * 0.88, cg * 0.88, cb * 0.88)] as CFArray,
                       locations: [0, 1])!
    ctx.drawLinearGradient(g, start: CGPoint(x: r.minX, y: r.maxY), end: CGPoint(x: r.maxX, y: r.minY), options: [])
    ctx.restoreGState()
    ctx.addPath(path)
    ctx.setStrokeColor(color(1, 1, 1, 0.18))
    ctx.setLineWidth(3)
    ctx.strokePath()
}

block(blue, 0, 0, 0.56, 0.64)
block(blue, 0.04, 0.12, 0.27, 0.48, lighten: 0.25)
block(blue, 0.31, 0.12, 0.21, 0.30, lighten: 0.25)
block(blue, 0.31, 0.42, 0.21, 0.18, lighten: 0.4)
block(coral, 0.56, 0, 0.44, 0.38)
block(green, 0.56, 0.38, 0.24, 0.26)
block(purple, 0.80, 0.38, 0.20, 0.26)
block(amber, 0, 0.64, 0.34, 0.36)
block(teal, 0.34, 0.64, 0.30, 0.36)
block(coral, 0.64, 0.64, 0.18, 0.18, lighten: 0.2)
block(green, 0.82, 0.64, 0.18, 0.18, lighten: 0.2)
block(purple, 0.64, 0.82, 0.12, 0.18, lighten: 0.2)
block(amber, 0.76, 0.82, 0.12, 0.18, lighten: 0.2)
block(blue, 0.88, 0.82, 0.12, 0.18, lighten: 0.2)
ctx.restoreGState()

// Thin highlight on the body edge.
ctx.addPath(CGPath(roundedRect: body.insetBy(dx: 1.5, dy: 1.5), cornerWidth: 184, cornerHeight: 184, transform: nil))
ctx.setStrokeColor(color(1, 1, 1, 0.12))
ctx.setLineWidth(3)
ctx.strokePath()

NSGraphicsContext.restoreGraphicsState()
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out))
print("wrote \(out)")
