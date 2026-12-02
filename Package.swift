// swift-tools-version: 6.0
import Foundation
import PackageDescription

// Embed Resources/Info.plist in the binary so Bundle.main reports the app version even when the
// executable runs outside the .app bundle (e.g. `swift run`, --bench, --selftest).
let infoPlist = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    .appendingPathComponent("Resources/Info.plist").path

let package = Package(
    name: "SpaceGoblin",
    platforms: [.macOS(.v15)],
    targets: [
        .executableTarget(
            name: "SpaceGoblin",
            path: "Sources/SpaceGoblin",
            swiftSettings: [.swiftLanguageMode(.v5)],
            linkerSettings: [
                .unsafeFlags(["-Xlinker", "-sectcreate", "-Xlinker", "__TEXT",
                              "-Xlinker", "__info_plist", "-Xlinker", infoPlist])
            ]
        )
    ]
)
