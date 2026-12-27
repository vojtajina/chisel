// swift-tools-version: 6.0
import PackageDescription

let settings: [SwiftSetting] = [.swiftLanguageMode(.v5)]

let package = Package(
    name: "WriterHarness",
    platforms: [.macOS(.v15)],
    products: [.executable(name: "WriterHarness", targets: ["WriterHarness"])],
    targets: [
        .target(name: "WriterCore", swiftSettings: settings),
        .executableTarget(name: "WriterHarness", dependencies: ["WriterCore"], swiftSettings: settings),
        .testTarget(name: "WriterCoreTests", dependencies: ["WriterCore"], swiftSettings: settings),
    ]
)
