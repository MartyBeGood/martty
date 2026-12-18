// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "MarttyCore",
    platforms: [.macOS("27.0")],
    products: [
        .library(name: "MarttyCore", targets: ["MarttyCore"]),
    ],
    dependencies: [
        .package(url: "https://github.com/LebJe/TOMLKit.git", exact: "0.6.0"),
    ],
    targets: [
        .target(name: "MarttyCore", dependencies: ["TOMLKit"]),
        .testTarget(name: "MarttyCoreTests", dependencies: ["MarttyCore"], resources: [.copy("Fixtures")]),
    ]
)
