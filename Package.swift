// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "TCountCore",
    platforms: [
        .iOS(.v17),
        .macOS(.v14)
    ],
    products: [
        .library(name: "TCountCore", targets: ["TCountCore"])
    ],
    targets: [
        .target(
            name: "TCountCore",
            path: "TCount/Core"
        ),
        .testTarget(
            name: "TCountCoreTests",
            dependencies: ["TCountCore"],
            path: "Tests/TCountCoreTests"
        )
    ]
)
