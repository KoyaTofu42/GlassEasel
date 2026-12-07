// swift-tools-version: 6.0
// Copyright 2026 GlassEasel Contributors
// Licensed under the Apache License, Version 2.0

import PackageDescription

let package = Package(
    name: "GlassEaselProtocol",
    platforms: [
        .macOS(.v14),
        .iOS(.v17)
    ],
    products: [
        .library(
            name: "GlassEaselProtocol",
            targets: ["GlassEaselProtocol"]
        )
    ],
    targets: [
        .target(
            name: "GlassEaselProtocol",
            path: "Sources/GlassEaselProtocol"
        )
    ]
)
