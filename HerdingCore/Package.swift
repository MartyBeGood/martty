// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "HerdingCore",
    platforms: [.macOS("27.0")],
    products: [
        .library(name: "HerdingCore", targets: ["HerdingCore"]),
    ],
    targets: [
        .target(name: "HerdingCore"),
        .testTarget(name: "HerdingCoreTests", dependencies: ["HerdingCore"], resources: [.copy("Fixtures")]),
    ]
)
