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

    static func fileFill(colorIndex: Int, category: FileCategory, mode: ColorMode) -> RGB {
        switch mode {
        case .folder: return base(colorIndex).mix(.white, 0.84)
        case .fileType: return category.rgb.mix(.white, 0.12)
        }
    }
}

enum FileCategory: Int, CaseIterable, Identifiable {
    case video, audio, image, document, archive, code, application, diskImage, other

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .video: "Video"
        case .audio: "Audio"
        case .image: "Images"
        case .document: "Documents"
        case .archive: "Archives"
        case .code: "Code & Data"
        case .application: "Apps"
        case .diskImage: "Disk Images"
        case .other: "Other"
        }
    }

    var rgb: RGB {
        switch self {
        case .video: RGB(0.92, 0.36, 0.42)
        case .audio: RGB(0.95, 0.56, 0.26)
        case .image: RGB(0.95, 0.78, 0.27)
        case .document: RGB(0.36, 0.60, 0.97)
        case .archive: RGB(0.64, 0.45, 0.92)
        case .code: RGB(0.30, 0.76, 0.53)
        case .application: RGB(0.25, 0.74, 0.84)
        case .diskImage: RGB(0.85, 0.46, 0.76)
        case .other: RGB(0.62, 0.64, 0.68)
        }
    }

    private static let table: [String: FileCategory] = {
        var t: [String: FileCategory] = [:]
        func add(_ c: FileCategory, _ exts: String) {
            for e in exts.split(separator: " ") { t[String(e)] = c }
        }
        add(.video, "mov mp4 m4v avi mkv wmv flv webm mpg mpeg 3gp mts m2ts vob ts prproj fcpxml braw r3d")
        add(.audio, "mp3 m4a aac wav aif aiff flac ogg opus wma caf alac mid midi m4p m4r band logicx")
        add(.image, "jpg jpeg png gif heic heif tif tiff bmp raw cr2 cr3 nef arw dng orf rw2 psd ai svg webp ico icns sketch fig xcf exr hdr avif")
        add(.document, "pdf doc docx xls xlsx ppt pptx pages numbers key txt rtf md csv epub mobi odt ods odp tex log")
        add(.archive, "zip gz tgz bz2 xz 7z rar tar lz lzma zst xip cpio sit sitx")
        add(.code, "swift m mm h c cc cpp hpp js ts tsx jsx py rb go rs java kt cs php html css scss json xml yaml yml plist sql db sqlite sqlite3 o a dylib so jar class pyc wasm map lock nib car storyboard strings")
        add(.application, "app exe msi apk ipa appex framework")
        add(.diskImage, "dmg iso img sparseimage sparsebundle vmdk vdi qcow2 vhd vhdx toast cdr")
        return t
    }()

    static func of(_ ext: String) -> FileCategory {
        table[ext] ?? .other
    }
}
