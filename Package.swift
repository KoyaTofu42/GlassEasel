// swift-tools-version: 6.0
// Copyright 2026 GlassEasel Contributors
// Licensed under the Apache License, Version 2.0

import PackageDescription

let package = Package(
    name: "GlassEasel",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(
            name: "GlassEaselMacCore",
            targets: ["GlassEaselMacCore"]
        ),
        .executable(
            name: "GlassEaselMac",
            targets: ["GlassEaselMac"]
        )
    ],
    dependencies: [
        .package(path: "Packages/GlassEaselProtocol")
    ],
    targets: [
        .target(
            name: "CGVirtualDisplayBridge",
            path: "MacHost/CGVirtualDisplayBridge",
            publicHeadersPath: "include",
            linkerSettings: [
                .linkedFramework("CoreGraphics"),
                .linkedFramework("Foundation")
            ]
        ),
        .target(
            name: "GlassEaselMacCore",
            dependencies: [
                .product(name: "GlassEaselProtocol", package: "GlassEaselProtocol"),
                "CGVirtualDisplayBridge"
            ],
            path: "MacHost/GlassEaselMacCore",
            swiftSettings: [
                .define("ENABLE_VIRTUAL_DISPLAY")
            ],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("ApplicationServices"),
                .linkedFramework("CoreGraphics"),
                .linkedFramework("CoreMedia"),
                .linkedFramework("CoreVideo"),
                .linkedFramework("Network"),
                .linkedFramework("ScreenCaptureKit"),
                .linkedFramework("VideoToolbox")
            ]
        ),
        .executableTarget(
            name: "GlassEaselMac",
            dependencies: [
                .product(name: "GlassEaselProtocol", package: "GlassEaselProtocol"),
                "GlassEaselMacCore"
            ],
            path: "MacHost/GlassEaselMac",
            exclude: ["Info.plist", "Assets.xcassets"],
            swiftSettings: [
                .define("ENABLE_VIRTUAL_DISPLAY")
            ]
        ),
        .testTarget(
            name: "GlassEaselProtocolTests",
            dependencies: [
                .product(name: "GlassEaselProtocol", package: "GlassEaselProtocol")
            ],
            path: "Tests/GlassEaselProtocolTests"
        ),
        .testTarget(
            name: "GlassEaselMacCoreTests",
            dependencies: [
                .product(name: "GlassEaselProtocol", package: "GlassEaselProtocol"),
                "GlassEaselMacCore"
            ],
            path: "Tests/GlassEaselMacCoreTests"
        )
    ]
)
