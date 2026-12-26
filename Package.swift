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
    // iOS is declared for RESOLUTION ONLY, and nothing here compiles for it.
    //     An iOS app that links a macOS-only product through this package needs
    //     this floor to exist or SwiftPM applies a default below CoreKit's iOS
    //     17.0, and resolution fails before any target is built. The consumer
    //     gates the edge with `.when(platforms: [.macOS])`, so ShellKit itself is
    //     never compiled for iOS — `Process`, which most of this package is
    //     about, does not exist there.
    //     STATUS: resolves on iOS, does not compile on iOS, by design. Backlog
    //     def5d8af. A direct iOS consumer gets missing-API errors rather than a
    //     manifest refusal; the honest fix is a product split, which is a fleet
    //     API decision and is tracked separately.
    platforms: [.macOS(.v14), .iOS(.v17)],
    products: [
        .library(name: "ShellKit", targets: ["ShellKit"]),
        .library(name: "ShellKitTerminal", targets: ["ShellKitTerminal"]),
    ],
    dependencies: [
        .package(url: "https://github.com/obyw-one/CoreKit.git", from: "0.25.0"),
        .package(url: "https://github.com/swiftlang/swift-docc-plugin.git", from: "1.5.0"),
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
