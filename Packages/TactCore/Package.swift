// swift-tools-version:5.9
import PackageDescription

// Pure-Swift core: no AppKit, no private frameworks. Everything here must be
// testable with `swift test` using synthetic or recorded touch frames.
let package = Package(
    name: "TactCore",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "TactCore", targets: ["TactCore"]),
    ],
    targets: [
        .target(name: "TactCore"),
        .testTarget(name: "TactCoreTests", dependencies: ["TactCore"]),
    ]
)
