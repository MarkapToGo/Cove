// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Cove",
    defaultLocalization: "en",
    platforms: [.macOS(.v26)],
    targets: [
        .target(name: "CoveCore"),
        .executableTarget(
            name: "Cove",
            dependencies: ["CoveCore"],
            swiftSettings: [.defaultIsolation(MainActor.self)]
        ),
        .testTarget(name: "CoveCoreTests", dependencies: ["CoveCore"]),
        .testTarget(name: "CoveTests", dependencies: ["Cove", "CoveCore"]),
    ]
)
