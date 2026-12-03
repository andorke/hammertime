// swift-tools-version: 6.0
import PackageDescription

// SwiftPM package manifest for Hammertime.

let package = Package(
    name: "Hammertime",
    platforms: [
        .macOS(.v15),
    ],
    products: [
        .library(
            name: "HammertimeCore",
            targets: ["HammertimeCore"]
        ),
        .executable(
            name: "HammertimeApp",
            targets: ["HammertimeApp"]
        ),
        .executable(
            name: "hammer",
            targets: ["HammertimeCLI"]
        ),
    ],
    dependencies: [
        .package(path: "Vendor/libghostty-spm"),
        .package(url: "https://github.com/krzyzanowskim/STTextView.git", from: "2.4.1"),
        .package(url: "https://github.com/krzyzanowskim/STTextView-Plugin-Neon.git", revision: "5a30db4ce7908a5414e7b499e2379bdc49991cd1"),
    ],
    targets: [
        .target(
            name: "HammertimeCore",
            exclude: ["AGENTS.md"]
        ),
        .executableTarget(
            name: "HammertimeApp",
            dependencies: [
                "HammertimeCore",
                .product(name: "GhosttyTerminal", package: "libghostty-spm"),
                .product(name: "STTextView", package: "STTextView"),
                .product(name: "STTextView-Plugin-Neon", package: "STTextView-Plugin-Neon"),
            ],
            exclude: ["AGENTS.md"],
            resources: [
                .copy("Resources"),
            ]
        ),
        .executableTarget(
            name: "HammertimeCLI",
            dependencies: ["HammertimeCore"],
            exclude: ["AGENTS.md"]
        ),
        .testTarget(
            name: "HammertimeCoreTests",
            dependencies: ["HammertimeCore"]
        ),
        .testTarget(
            name: "HammertimeAppTests",
            dependencies: ["HammertimeApp"]
        ),
    ]
)
