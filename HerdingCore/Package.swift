// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "HerdingCore",
    platforms: [.macOS("27.0")],
    products: [
        .library(name: "HerdingCore", targets: ["HerdingCore"]),
    ],
    dependencies: [
        .package(url: "https://github.com/LebJe/TOMLKit.git", exact: "0.6.0"),
    ],
    targets: [
        .target(name: "HerdingCore", dependencies: ["TOMLKit"]),
        .testTarget(name: "HerdingCoreTests", dependencies: ["HerdingCore"], resources: [.copy("Fixtures")]),
    ]
)
