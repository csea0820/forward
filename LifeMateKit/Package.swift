// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "LifeMateKit",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "LifeMateKit", targets: ["LifeMateKit"])
    ],
    targets: [
        .target(name: "LifeMateKit"),
        .testTarget(name: "LifeMateKitTests", dependencies: ["LifeMateKit"])
    ]
)
