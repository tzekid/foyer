// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "FoyerMarkers",
    platforms: [
        .tvOS("26.0"),
        .macOS(.v15),
    ],
    products: [
        .library(
            name: "FoyerMarkers",
            targets: ["FoyerMarkers"]
        ),
        .library(
            name: "CMarkersCore",
            targets: ["CMarkersCore"]
        ),
    ],
    targets: [
        .target(
            name: "CMarkersCore",
            path: "Sources/CMarkersCore",
            publicHeadersPath: "include",
            cSettings: [
                .unsafeFlags(["-std=c23", "-fbounds-safety", "-Wall", "-Wextra", "-Werror"]),
            ]
        ),
        .target(
            name: "FoyerMarkers",
            dependencies: ["CMarkersCore"],
            path: "Sources/FoyerMarkers",
            swiftSettings: [
                .swiftLanguageMode(.v6),
            ]
        ),
        .testTarget(
            name: "FoyerMarkersTests",
            dependencies: ["FoyerMarkers", "CMarkersCore"],
            path: "Tests/FoyerMarkersTests",
            swiftSettings: [
                .swiftLanguageMode(.v6),
            ]
        ),
    ]
)
