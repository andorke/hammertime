// swift-tools-version: 6.0
import PackageDescription

// SwiftPM package manifest for Phasm.

let package = Package(
    name: "Phasm",
    platforms: [
        .macOS(.v15),
    ],
    products: [
        .library(
            name: "PhasmCore",
            targets: ["PhasmCore"]
        ),
        .executable(
            name: "PhasmApp",
            targets: ["PhasmApp"]
        ),
        .executable(
            name: "phasm",
            targets: ["PhasmCLI"]
        ),
    ],
    dependencies: [
        .package(url: "https://github.com/Lakr233/libghostty-spm.git", exact: "1.6.20260929"),
        .package(url: "https://github.com/krzyzanowskim/STTextView.git", from: "2.4.1"),
        .package(url: "https://github.com/krzyzanowskim/STTextView-Plugin-Neon.git", revision: "5a30db4ce7908a5414e7b499e2379bdc49991cd1"),
    ],
    targets: [
        .target(
            name: "PhasmCore"
        ),
        .executableTarget(
            name: "PhasmApp",
            dependencies: [
                "PhasmCore",
                .product(name: "GhosttyTerminal", package: "libghostty-spm"),
                .product(name: "STTextView", package: "STTextView"),
                .product(name: "STTextView-Plugin-Neon", package: "STTextView-Plugin-Neon"),
            ],
            resources: [
                .copy("Resources"),
            ]
        ),
        .executableTarget(
            name: "PhasmCLI",
            dependencies: ["PhasmCore"]
        ),
        .testTarget(
            name: "PhasmCoreTests",
            dependencies: ["PhasmCore"]
        ),
    ]
)
