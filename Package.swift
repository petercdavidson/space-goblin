// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "SpaceGoblin",
    platforms: [.macOS(.v15)],
    targets: [
        .executableTarget(
            name: "SpaceGoblin",
            path: "Sources/SpaceGoblin",
            swiftSettings: [.swiftLanguageMode(.v5)]
        )
    ]
)
