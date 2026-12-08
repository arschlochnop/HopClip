// swift-tools-version: 5.9
// HopClipCore：核心业务模块（Storage / SearchService / ClipboardMonitor / PasteService）

import PackageDescription

let package = Package(
    name: "HopClipCore",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(
            name: "HopClipCore",
            targets: ["HopClipCore"]
        ),
        .executable(
            name: "HopClipBenchmark",
            targets: ["HopClipBenchmark"]
        )
    ],
    dependencies: [
        .package(url: "https://github.com/groue/GRDB.swift.git", from: "6.29.3")
    ],
    targets: [
        .target(
            name: "HopClipCore",
            dependencies: [
                .product(name: "GRDB", package: "GRDB.swift")
            ]
        ),
        .executableTarget(
            name: "HopClipBenchmark",
            dependencies: [
                "HopClipCore",
                .product(name: "GRDB", package: "GRDB.swift")
            ]
        ),
        .testTarget(
            name: "HopClipCoreTests",
            dependencies: ["HopClipCore"]
        )
    ]
)
