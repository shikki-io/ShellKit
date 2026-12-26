// swift-tools-version: 6.2

import PackageDescription

/// Upcoming features enabled explicitly, so the package keeps 6.2 semantics:
/// NonisolatedNonsendingByDefault and InferIsolatedConformances. No defaultIsolation: ShellKit is a library.
let approachableConcurrency: [SwiftSetting] = [
    .enableUpcomingFeature("NonisolatedNonsendingByDefault"),
    .enableUpcomingFeature("InferIsolatedConformances"),
]

/// Platform declarations for ShellKit.
///
/// `platforms` constrains Apple platforms only; Linux and Windows take no entry
/// here and are gated by CI instead. Linux is covered by
/// `.woodpecker/linux-build.yml`, which builds AND runs the whole suite, because
/// signals, pipes and exit detection are exactly where Darwin and Linux differ.
/// Windows has `canImport(WinSDK)` branches in `InteractiveProcess`,
/// `PipeReading` and `ProcessExit`, but no Windows toolchain has ever compiled
/// them: `.woodpecker/windows-build.yml` stays dormant until an agent labelled
/// `platform: windows/amd64` exists, and nothing here, in the README or in the
/// CHANGELOG claims Windows support until it is green (backlog afb8cd83).
///
/// ## The Apple floors are a resolution contract, not a support claim
///
/// SwiftPM builds a dependency at the DEPENDENCY's own floor, never the app's,
/// so a platform this package omits is resolved at SwiftPM's oldest version for
/// it. That is measured, not hypothetical — before these floors existed,
/// building a consumer for iOS failed with:
///
///     error: The package product 'CoreKit-product' requires minimum platform
///     version 17.0 for the iOS platform, but this target supports 15.0
///     (in target 'ShellKit')
///
/// A consuming app CANNOT override a dependency's floor, which is the whole
/// reason these entries exist.
///
/// Declaring a platform does NOT mean the package compiles there. `Process`
/// does not exist on iOS, tvOS, watchOS or visionOS, and most of this package is
/// about `Process`, so those four resolve and then fail to compile, by design. A
/// consumer gates the edge with `.when(platforms: [.macOS])`. The per-platform
/// table of what resolves, compiles and runs is in the README and the DocC
/// landing page; `PlatformDeclarationTests` pins these floors.
///
/// iOS 17, macOS 14, tvOS 18 and visionOS 1 are copied from CoreKit's own
/// manifest and never invented. watchOS 10 is the single DERIVED floor: CoreKit
/// declares no watchOS, so this applies CoreKit's stated visionOS rule, "the
/// release that matches iOS 17", whose watchOS answer is 10. It is higher than
/// the default CoreKit falls back to, which is the safe direction. The durable
/// fix is for CoreKit to declare watchOS so one source governs every consumer.
let package = Package(
    name: "ShellKit",
    // WHY: macOS is gated locally by `kagami test --scope ShellKit --strict`; `--scope ShellKitTests` resolves to no runnable scope.
    platforms: [.macOS(.v14), .iOS(.v17), .tvOS(.v18), .visionOS(.v1), .watchOS(.v10)],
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
