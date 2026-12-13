// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "OpenWindow",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(
            name: "OpenWindowKit",
            targets: ["OpenWindowKit"]
        ),
        .executable(
            name: "ow",
            targets: ["ow"]
        ),
        .executable(
            name: "OpenWindowApp",
            targets: ["OpenWindowApp"]
        )
    ],
    dependencies: [
        .package(url: "https://github.com/apple/swift-argument-parser", from: "1.5.0")
    ],
    targets: [
        .target(
            name: "OpenWindowKit",
            path: "Sources/OpenWindowKit",
            resources: [
                .process("Resources")
            ]
        ),
        .executableTarget(
            name: "ow",
            dependencies: [
                "OpenWindowKit",
                .product(name: "ArgumentParser", package: "swift-argument-parser")
            ],
            path: "Sources/ow"
        ),
        .executableTarget(
            name: "OpenWindowApp",
            dependencies: [
                "OpenWindowKit"
            ],
            path: "Sources/OpenWindowApp"
        ),
        .testTarget(
            name: "OpenWindowKitTests",
            dependencies: [
                "OpenWindowKit"
            ],
            path: "Tests/OpenWindowKitTests"
        )
    ]
)
