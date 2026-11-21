// swift-tools-version:6.0
import PackageDescription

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
