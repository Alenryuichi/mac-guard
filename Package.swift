// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "MacGuard",
    platforms: [
        .macOS(.v13)
    ],
    products: [
        .library(name: "MacGuardCore", targets: ["MacGuardCore"]),
        .executable(name: "MacGuard", targets: ["MacGuard"])
    ],
    targets: [
        .target(
            name: "MacGuardCore",
            path: "Sources/MacGuardCore",
            resources: [
                .copy("Resources")
            ]
        ),
        .executableTarget(
            name: "MacGuard",
            dependencies: ["MacGuardCore"],
            path: "Sources/MacGuard"
        ),
        .testTarget(
            name: "MacGuardTests",
            dependencies: ["MacGuardCore"],
            path: "Tests/MacGuardTests"
        )
    ]
)
