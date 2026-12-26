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
    // Every Apple platform the fleet's products ship on, each at CoreKit's own
    //     declared floor (CoreKit/Package.swift) — a floor is never invented here.
    //     iOS 17 / macOS 14 / tvOS 18 / visionOS 1 are CoreKit's four. tvOS is 18
    //     and not 17 because CoreKit raised it deliberately: an UNDECLARED platform
    //     builds at SwiftPM's oldest supported version for it, and a consuming app
    //     CANNOT override a dependency's floor. The same mechanism is why these
    //     entries must exist here at all.
    //     WATCHOS IS DELIBERATELY ABSENT: CoreKit declares no watchOS floor, so there
    //     is none to copy. Declaring one here would invent a number AND reproduce the
    //     exact defect CoreKit's tvOS comment records — ShellKit would pin watchOS
    //     while CoreKit resolved at SwiftPM's default. watchOS has to land in CoreKit
    //     first; see backlog, and the report on #72.
    //     WATCHOS 10 IS DERIVED, NOT COPIED, and it is the one floor here with no
    //     direct CoreKit counterpart: CoreKit declares iOS 17 / macOS 14 / tvOS 18 /
    //     visionOS 1 and NO watchOS. Rather than invent a number, this applies
    //     CoreKit's own stated rule for visionOS — "the release that matches iOS 17,
    //     the iOS floor above" — to watchOS, whose iOS 17 contemporary is watchOS 10.
    //     The durable fix is for CoreKit to declare watchOS so there is one source;
    //     until then this floor is higher than the SwiftPM default CoreKit resolves
    //     at, which is the safe direction (a consumer may require newer, never older).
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
