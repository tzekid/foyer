// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "FoyerPilotCore",
    platforms: [
        .tvOS(.v17),
        .macOS(.v14),
    ],
    products: [
        .library(
            name: "CPilotCore",
            targets: ["CPilotCore"]
        ),
        .library(
            name: "FoyerPilotEngine",
            targets: ["FoyerPilotEngine"]
        ),
    ],
    dependencies: [
        .package(path: "../../.deps/FFmpegBuild"),
    ],
    targets: [
        .target(
            name: "CPilotCore",
            dependencies: [
                .product(name: "AetherFFmpegBuild", package: "FFmpegBuild"),
            ],
            path: "Sources/CPilotCore",
            publicHeadersPath: "include",
            cSettings: [
                .unsafeFlags(["-std=c23", "-fbounds-safety", "-Wall", "-Wextra"]),
            ]
        ),
        .target(
            name: "FoyerPilotEngine",
            dependencies: [
                "CPilotCore",
                .product(name: "AetherFFmpegBuild", package: "FFmpegBuild"),
            ],
            path: "Sources/FoyerPilotEngine",
            swiftSettings: [
                .swiftLanguageMode(.v6),
            ]
        ),
        .testTarget(
            name: "FoyerPilotCoreTests",
            dependencies: [
                "CPilotCore",
                "FoyerPilotEngine",
            ],
            path: "Tests/FoyerPilotCoreTests",
            swiftSettings: [
                .swiftLanguageMode(.v6),
            ]
        ),
    ]
)
