// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "PlateCore",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [.library(name: "PlateCore", targets: ["PlateCore"])],
    targets: [
        .target(name: "PlateCore"),
        .testTarget(name: "PlateCoreTests", dependencies: ["PlateCore"]),
    ]
)
