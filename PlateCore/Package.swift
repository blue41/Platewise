// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "PlateCore",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [.library(name: "PlateCore", targets: ["PlateCore"])],
    targets: [
        .target(name: "PlateCore"),
        // The on-device vs Claude comparison harness. Mac only; see the README.
        .executableTarget(name: "plate-compare", dependencies: ["PlateCore"], path: "Sources/PlateCompare"),
        .testTarget(name: "PlateCoreTests", dependencies: ["PlateCore"]),
    ]
)
