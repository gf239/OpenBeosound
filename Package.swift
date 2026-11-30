// swift-tools-version:6.0
import PackageDescription

// Both targets use the Swift 5 language mode: the sources do not pass the data-race checks of Swift 6.
let package = Package(
    name: "OpenBeosound",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(
            name: "OpenBeosound",
            path: "Sources/OpenBeosound",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(
            name: "OpenBeosoundTests",
            dependencies: ["OpenBeosound"],
            path: "Tests/OpenBeosoundTests",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
    ]
)
