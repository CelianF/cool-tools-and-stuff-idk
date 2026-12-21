// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "CoolTools",
    platforms: [.macOS(.v26)],
    targets: [
        .executableTarget(
            name: "CoolTools",
            path: "Sources/CoolTools",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        // The Finder right-click extension, packaged by scripts/build.sh into Contents/PlugIns.
        .executableTarget(
            name: "CoolToolsFinder",
            path: "Sources/CoolToolsFinder",
            swiftSettings: [.swiftLanguageMode(.v5), .unsafeFlags(["-application-extension"])],
            linkerSettings: [.unsafeFlags(["-Xlinker", "-e", "-Xlinker", "_NSExtensionMain", "-Xlinker", "-application_extension"])]
        ),
    ]
)
