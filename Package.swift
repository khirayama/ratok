// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Ratok",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "Ratok", targets: ["Ratok"]), .executable(name: "RatokCLI", targets: ["RatokCLI"])],
    dependencies: [.package(url: "https://github.com/sparkle-project/Sparkle", exact: "2.10.1")],
    targets: [
        .target(name: "UsageCore"),
        // The Claude Code status line runs a copy of this helper outside the app bundle, so it must
        // not link Sparkle, which only resolves from the bundle's Frameworks folder.
        // The terminal dashboard stays out of the app binary; only RatokCLI links it.
        .target(name: "RatokTerminal", dependencies: ["UsageCore"]),
        .executableTarget(name: "RatokCLI", dependencies: ["UsageCore", "RatokTerminal"]),
        .executableTarget(name: "Ratok", dependencies: ["UsageCore", .product(name: "Sparkle", package: "Sparkle")], resources: [.process("Resources")], swiftSettings: [
            .defaultIsolation(MainActor.self),
            .enableUpcomingFeature("NonisolatedNonsendingByDefault")
        ], linkerSettings: [.unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"])]),
        .testTarget(name: "UsageCoreTests", dependencies: ["UsageCore"]),
        .testTarget(name: "RatokTerminalTests", dependencies: ["RatokTerminal", "UsageCore"]),
        .testTarget(name: "RatokTests", dependencies: ["Ratok", "UsageCore"])
    ]
)
