// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "AIUsageBar",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "UsageCore", targets: ["UsageCore"]),
        .executable(name: "AIUsageBar", targets: ["AIUsageBar"]),
        .executable(name: "render-states", targets: ["render-states"]),
    ],
    targets: [
        // No AppKit and no OS calls: everything outside the process arrives
        // through the protocols in Ports/. ArchitectureGuardTests fails on an
        // OS call here, since Foundation itself would let one compile.
        .target(name: "UsageCore"),
        // The real machine behind the ports. Only the app and the tests link it.
        .target(name: "UsageAdapters", dependencies: ["UsageCore"]),
        .executableTarget(
            name: "AIUsageBar",
            dependencies: ["UsageCore", "UsageAdapters"],
            resources: [.copy("Resources/Logos"), .copy("Resources/prices.json")]
        ),
        .executableTarget(name: "render-states", dependencies: ["UsageCore"]),
        .testTarget(
            name: "UsageCoreTests",
            dependencies: ["UsageCore", "UsageAdapters"],
            // Lowercase to match the folder git tracks: on a case-insensitive disk
            // Tests/ would open the same folder under a name git does not record.
            path: "tests/UsageCoreTests",
            resources: [.copy("Fixtures")]
        ),
    ]
)
