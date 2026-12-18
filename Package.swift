// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "Pointe",
    defaultLocalization: "en",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "PointeCore", type: .static, targets: ["PointeCore"]),
        .executable(name: "Pointe", targets: ["Pointe"]),
    ],
    targets: [
        .target(
            name: "PointeCore",
            resources: [
                .process("Resources"),
            ]
        ),
        .executableTarget(
            name: "Pointe",
            dependencies: ["PointeCore"]
        ),
        .testTarget(
            name: "PointeCoreTests",
            dependencies: ["PointeCore"]
        ),
    ]
)
