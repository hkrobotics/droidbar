// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "DroidbarCore",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "DroidbarCore", targets: ["DroidbarCore"]),
    ],
    targets: [
        .target(name: "DroidbarCore", path: "Sources/DroidbarCore"),
        .testTarget(
            name: "DroidbarCoreTests",
            dependencies: ["DroidbarCore"],
            path: "Tests/DroidbarCoreTests"
        ),
    ]
)
