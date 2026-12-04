import AppKit
import SwiftUI

struct RGB: Equatable {
    var r: CGFloat
    var g: CGFloat
    var b: CGFloat

    init(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat) {
        self.r = r; self.g = g; self.b = b
    }

    static let white = RGB(1, 1, 1)
    static let black = RGB(0, 0, 0)

    func mix(_ o: RGB, _ t: CGFloat) -> RGB {
        RGB(r + (o.r - r) * t, g + (o.g - g) * t, b + (o.b - b) * t)
    }

    func cg(_ alpha: CGFloat = 1) -> CGColor { CGColor(srgbRed: r, green: g, blue: b, alpha: alpha) }
    var color: Color { Color(.sRGB, red: r, green: g, blue: b) }

    /// Perceived lightness, 0...1.
    var luminance: CGFloat {
        func lin(_ c: CGFloat) -> CGFloat { c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
        return 0.2126 * lin(r) + 0.7152 * lin(g) + 0.0722 * lin(b)
    }

    var prefersDarkText: Bool { luminance > 0.36 }

    /// For parts of the map not fully read yet: mostly gray, and a little darker.
    func muted(_ on: Bool = true) -> RGB {
        guard on else { return self }
        let y = 0.2126 * r + 0.7152 * g + 0.0722 * b
        return mix(RGB(y, y, y), 0.65).mix(Palette.background, 0.22)
    }
}

enum Palette {
    static let background = RGB(0.09, 0.09, 0.10)

    /// One hue per top-level item in folder mode.
    static let bases: [RGB] = [
        RGB(0.30, 0.53, 0.93),  // blue
        RGB(0.91, 0.40, 0.42),  // coral
        RGB(0.27, 0.70, 0.46),  // green
        RGB(0.60, 0.45, 0.92),  // purple
        RGB(0.88, 0.60, 0.24),  // amber
        RGB(0.20, 0.66, 0.68),  // teal
        RGB(0.88, 0.42, 0.66),  // pink
        RGB(0.42, 0.49, 0.90),  // indigo
        RGB(0.68, 0.58, 0.40),  // tan
    ]

    static let folderGray = RGB(0.27, 0.28, 0.31)
    static let freeSpace = RGB(0.22, 0.23, 0.25)
    static let unscanned = RGB(0.15, 0.155, 0.17)
    static let unaccounted = RGB(0.19, 0.17, 0.17)

    static func base(_ index: Int) -> RGB { bases[index % bases.count] }

    static func directoryFill(colorIndex: Int, depth: Int, mode: ColorMode) -> RGB {
        switch mode {
        case .folder:
            return base(colorIndex).mix(.white, min(CGFloat(depth) * 0.13, 0.62))
        case .fileType:
            return folderGray.mix(.white, min(CGFloat(depth) * 0.06, 0.3))
        }
    }

    static func fileFill(colorIndex: Int, category: RGB, mode: ColorMode) -> RGB {
        switch mode {
        case .folder: return base(colorIndex).mix(.white, 0.84)
        case .fileType: return category.mix(.white, 0.12)
        }
    }
}

/// One file-type category for Color By File Type: a name, a color and the file extensions in it.
/// Peter can edit these in Settings → File Types.
struct FileTypeCategory: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    /// sRGB, "#RRGGBB".
    var hex: String
    /// Lowercase, without the dot.
    var extensions: [String]

    var rgb: RGB { RGB(hex: hex) ?? FileTypes.defaultOther }
}

/// The file-type categories in use. A file takes the color of the first category that lists
/// its extension, or Other. Files inside a package (an .app, a .photoslibrary…) whose own
/// extension is listed take the package's category instead.
struct FileTypes: Equatable, Codable {
    /// Category index for files in no category.
    static let other = -1
    static let defaultOther = RGB(0.62, 0.64, 0.68)

    var categories: [FileTypeCategory]
    var otherHex: String

    private var lookup: [String: Int] = [:]

    init(categories: [FileTypeCategory], otherHex: String) {
        self.categories = categories
        self.otherHex = otherHex
        rebuildLookup()
    }

    private enum CodingKeys: String, CodingKey { case categories, otherHex }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        categories = try c.decode([FileTypeCategory].self, forKey: .categories)
        otherHex = try c.decode(String.self, forKey: .otherHex)
        rebuildLookup()
    }

    static func == (a: FileTypes, b: FileTypes) -> Bool {
        a.categories == b.categories && a.otherHex == b.otherHex
    }

    /// Call after changing `categories`.
    mutating func rebuildLookup() {
        var t: [String: Int] = [:]
        for (i, c) in categories.enumerated() {
            for e in c.extensions where t[e] == nil { t[e] = i }
        }
        lookup = t
    }

    func category(of ext: String) -> Int { lookup[ext] ?? Self.other }

    /// The category a package's contents take on, or nil.
    func packageCategory(of node: FileNode) -> Int? {
        guard node.flags.contains(.package) else { return nil }
        return lookup[node.fileExtension]
    }

    func rgb(_ i: Int) -> RGB {
        i >= 0 && i < categories.count ? categories[i].rgb : (RGB(hex: otherHex) ?? Self.defaultOther)
    }

    func name(_ i: Int) -> String {
        i >= 0 && i < categories.count ? categories[i].name : "Other"
    }

    /// Normalizes typed extensions: "*.JPG, .png tiff" → ["jpg", "png", "tiff"].
    static func parseExtensions(_ text: String) -> [String] {
        var seen = Set<String>()
        return text.split(whereSeparator: { $0 == " " || $0 == "," || $0 == ";" || $0 == "\n" })
            .map { $0.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "*.")) }
            .filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    static let standard: FileTypes = {
        func c(_ name: String, _ rgb: RGB, _ exts: String) -> FileTypeCategory {
            FileTypeCategory(name: name, hex: rgb.hex, extensions: exts.split(separator: " ").map(String.init))
        }
        return FileTypes(categories: [
            c("Video", RGB(0.92, 0.36, 0.42), "mov mp4 m4v avi mkv wmv flv webm mpg mpeg 3gp mts m2ts vob ts prproj fcpxml braw r3d"),
            c("Audio", RGB(0.95, 0.56, 0.26), "mp3 m4a aac wav aif aiff flac ogg opus wma caf alac mid midi m4p m4r band logicx"),
            c("Images", RGB(0.95, 0.78, 0.27), "jpg jpeg png gif heic heif tif tiff bmp raw cr2 cr3 nef arw dng orf rw2 psd ai svg webp ico icns sketch fig xcf exr hdr avif"),
            c("Documents", RGB(0.36, 0.60, 0.97), "pdf doc docx xls xlsx ppt pptx pages numbers key txt rtf md csv epub mobi odt ods odp tex log"),
            c("Archives", RGB(0.64, 0.45, 0.92), "zip gz tgz bz2 xz 7z rar tar lz lzma zst xip cpio sit sitx"),
            c("Code & Data", RGB(0.30, 0.76, 0.53), "swift m mm h c cc cpp hpp js ts tsx jsx py rb go rs java kt cs php html css scss json xml yaml yml plist sql db sqlite sqlite3 o a dylib so jar class pyc wasm map lock nib car storyboard strings"),
            c("Apps", RGB(0.25, 0.74, 0.84), "app exe msi apk ipa appex framework"),
            c("Disk Images", RGB(0.85, 0.46, 0.76), "dmg iso img sparseimage sparsebundle vmdk vdi qcow2 vhd vhdx toast cdr"),
        ], otherHex: defaultOther.hex)
    }()
}

extension RGB {
    init?(hex: String) {
        let h = hex.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        guard h.count == 6, let v = UInt32(h, radix: 16) else { return nil }
        self.init(CGFloat((v >> 16) & 0xFF) / 255, CGFloat((v >> 8) & 0xFF) / 255, CGFloat(v & 0xFF) / 255)
    }

    init(_ color: Color) {
        let ns = NSColor(color).usingColorSpace(.sRGB) ?? .gray
        self.init(ns.redComponent, ns.greenComponent, ns.blueComponent)
    }

    var hex: String {
        func byte(_ c: CGFloat) -> Int { Int((max(0, min(1, c)) * 255).rounded()) }
        return String(format: "#%02X%02X%02X", byte(r), byte(g), byte(b))
    }
}
