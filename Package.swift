// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "WriterHarness",
    platforms: [.macOS(.v15)],
    products: [
        .executable(name: "WriterHarness", targets: ["WriterHarness"]),
    ],
    targets: [
        .target(
            name: "WriterCore",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .executableTarget(
            name: "WriterHarness",
            dependencies: ["WriterCore"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(
            name: "WriterCoreTests",
            dependencies: ["WriterCore"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
    ]
)
