// swift-tools-version:5.9
import PackageDescription

// Test-only package. Its sources are symlinks to the production files in the app
// target, so `swift test` exercises the exact code that ships — no duplicated logic.
let package = Package(
    name: "BoringNotchCore",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "BoringNotchCore", targets: ["BoringNotchCore"])
    ],
    targets: [
        .target(name: "BoringNotchCore"),
        .testTarget(name: "BoringNotchCoreTests", dependencies: ["BoringNotchCore"])
    ]
)
