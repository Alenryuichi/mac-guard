// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "MacGuard",
    platforms: [
        .macOS(.v13)
    ],
    products: [
        .library(name: "MacGuardCore", targets: ["MacGuardCore"]),
        .executable(name: "MacGuard", targets: ["MacGuard"]),
        .executable(name: "macguard-cli", targets: ["MacGuardCLI"])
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
        .executableTarget(
            name: "MacGuardCLI",
            dependencies: ["MacGuardCore"],
            path: "Sources/MacGuardCLI"
        ),
        .testTarget(
            name: "MacGuardTests",
            dependencies: ["MacGuardCore"],
            path: "Tests/MacGuardTests"
        )
    ]
)
