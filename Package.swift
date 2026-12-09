// swift-tools-version: 6.2

import PackageDescription

// Swift 6.2's approachable concurrency, spec 4179a346 BR-62-02. Both are
// UPCOMING features rather than defaults, so they have to be named here or the
// package silently keeps 6.0 semantics while declaring tools-version 6.2.
//
//   * NonisolatedNonsendingByDefault (SE-0461): a `nonisolated async` function
//     now runs ON THE CALLER'S executor instead of hopping to the concurrent
//     one. For a subprocess kit that is the whole point of the migration, and
//     it is why the TWO heavy nonisolated spawn paths in Sources/ are now
//     spelled `@concurrent` (BR-62-03): `TimedShellExecutor.spawnAndWait` and
//     `TerminalProcess.run`. Spawning a child, draining its pipes and waiting
//     for its exit must NOT be inherited onto a caller's `@MainActor`. Every
//     other `async` declaration in the package either lives in an actor, is
//     reached from one of those two frames, or is already off-executor by
//     construction — and each carries a comment saying which, so an absent
//     `@concurrent` is a recorded decision rather than an oversight.
//   * InferIsolatedConformances (SE-0470): a conformance declared by a
//     globally-isolated type is inferred isolated to that actor rather than
//     silently requiring a nonisolated witness.
//
// No `defaultIsolation` here, and that is BR-62-04: ShellKit is a LIBRARY, so
// it stays nonisolated by default. `defaultIsolation(MainActor.self)` belongs
// to app UI modules only.
let approachableConcurrency: [SwiftSetting] = [
    .enableUpcomingFeature("NonisolatedNonsendingByDefault"),
    .enableUpcomingFeature("InferIsolatedConformances"),
]

let package = Package(
    name: "ShellKit",
    // `platforms` constrains Apple platforms only — Linux and Windows take no
    // entry here and are gated by CI instead:
    //   * macOS: the local gate, `kagami test --scope ShellKit --strict`.
    //     (NOT `--scope ShellKitTests`: that name appears only in the
    //     auto-discover cache `.kagami/scopes.toml`, which
    //     `.kagami/scopes.override.toml` supersedes, so it resolves to no
    //     runnable scope — the same trap that file records against itself.)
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
    ],
    dependencies: [
        .package(url: "https://github.com/obyw-one/CoreKit.git", from: "0.18.0"),
    ],
    targets: [
        .target(
            name: "ShellKit",
            dependencies: [.product(name: "CoreKit", package: "CoreKit")],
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
    ]
)
