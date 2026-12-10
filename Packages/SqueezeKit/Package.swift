// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "SqueezeKit",
    platforms: [.iOS(.v26), .macOS(.v26)],
    products: [
        .library(name: "SqueezeKit", targets: ["SqueezeKit"])
    ],
    targets: [
        .target(name: "SqueezeKit"),
        .testTarget(name: "SqueezeKitTests", dependencies: ["SqueezeKit"])
    ]
)
