// swift-tools-version: 6.2

import PackageDescription

/// Upcoming features enabled explicitly, so the package keeps 6.2 semantics:
/// NonisolatedNonsendingByDefault and InferIsolatedConformances. No defaultIsolation: ShellKit is a library.
let approachableConcurrency: [SwiftSetting] = [
    .enableUpcomingFeature("NonisolatedNonsendingByDefault"),
    .enableUpcomingFeature("InferIsolatedConformances"),
]

let package = Package(
    name: "ShellKit",
    // `platforms` constrains Apple platforms only — Linux and Windows take no
    // entry here and are gated by CI instead:
    // WHY: macOS is gated locally by `kagami test --scope ShellKit --strict`; `--scope ShellKitTests` resolves to no runnable scope.
    //   * Linux: `.woodpecker/linux-build.yml` builds AND runs the whole suite,
    //     because signals, pipes and exit detection are exactly where Darwin
    //     and Linux differ.
    //   * Windows: `canImport(WinSDK)` branches exist in InteractiveProcess,
    //     PipeReading and ProcessExit, but NOT ONE OF THEM HAS BEEN COMPILED BY
    //     A WINDOWS TOOLCHAIN. `.woodpecker/windows-build.yml` is committed and
    //     stays dormant until an agent labelled `platform: windows/amd64`
    //     exists. Every such branch is marked `// STATUS: compiles by
    //     inspection, unproven on Windows` and tracked as backlog afb8cd83.
    //     Nothing here, in the README or in the CHANGELOG claims Windows
    //     support until that pipeline is green.
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "ShellKit", targets: ["ShellKit"]),
        // WHY: the terminal renderer is its own product, and takes NO shikki-plugin-api dependency — plugin-api already depends on ShellKit (`ProjectAnalyzer` spawns `git`), so the reverse edge is a cycle SwiftPM refuses; the host adapts plugin-api's documents onto the renderer's own protocols.
        .library(name: "ShellKitTerminal", targets: ["ShellKitTerminal"]),
    ],
    dependencies: [
        .package(url: "https://github.com/obyw-one/CoreKit.git", from: "0.21.0"),
    ],
    targets: [
        .target(
            name: "ShellKit",
            dependencies: [.product(name: "CoreKit", package: "CoreKit")],
            swiftSettings: approachableConcurrency
        ),
        .target(
            name: "ShellKitTerminal",
            dependencies: [
                "ShellKit",
                .product(name: "CoreKit", package: "CoreKit"),
            ],
            swiftSettings: approachableConcurrency
        ),
        .testTarget(
            name: "ShellKitTests",
            dependencies: [
                "ShellKit",
                .product(name: "CoreKitTestSupport", package: "CoreKit"),
            ],
            swiftSettings: approachableConcurrency
        ),
        .testTarget(
            name: "ShellKitTerminalTests",
            dependencies: [
                "ShellKitTerminal",
                .product(name: "CoreKit", package: "CoreKit"),
            ],
            swiftSettings: approachableConcurrency
        ),
    ]
)
