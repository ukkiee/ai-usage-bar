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
        // No AppKit here: everything outside the process arrives through Environment,
        // so the whole target runs under swift test with fakes.
        .target(name: "UsageCore"),
        .executableTarget(
            name: "AIUsageBar",
            dependencies: ["UsageCore"],
            resources: [.copy("Resources/Logos"), .copy("Resources/prices.json")]
        ),
        .executableTarget(name: "render-states", dependencies: ["UsageCore"]),
        .testTarget(
            name: "UsageCoreTests",
            dependencies: ["UsageCore"],
            // Lowercase to match the folder git tracks: on a case-insensitive disk
            // Tests/ would open the same folder under a name git does not record.
            path: "tests/UsageCoreTests",
            resources: [.copy("Fixtures")]
        ),
    ]
)
