// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "ShellKit",
    // `platforms` constrains Apple platforms only — Linux and Windows take no
    // entry here and are gated by CI instead:
    //   * macOS: the local gate, `kagami test --scope ShellKitTests --strict`.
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
    // CoreKit is a TEST-ONLY dependency, and the library target below does not
    // name it: `ShellKit` stays Foundation-only, so a consumer links exactly
    // what it linked before this line existed. What it buys is `TestScratch`
    // from the `CoreKitTestSupport` product — a SPLIT product that depends on
    // CoreKit alone, declared for this purpose (CoreKit Package.swift: "Split
    // product so app targets can depend on CoreKit alone").
    //
    // The floor is 0.13.0, the EARLIEST tag that ships all three symbols this
    // package calls — `makeScratchDir(scope:)`, `removeScratchDir(_:)` and
    // `isInsideSandbox(_:)` — verified at 0.13.0, 0.14.0, 0.15.0, 0.16.0 and
    // 0.17.0 (3/3 at each). A low floor on a leaf kit is deliberate: ShellKit
    // sits under AIKit, shikki and six other packages, and a floor only ever
    // constrains a consumer UPWARD. Pinning 0.17.0 here would force every one
    // of them to move; `from: "0.13.0"` constrains nobody and still resolves to
    // the newest CoreKit their own graph already allows.
    //
    // Not a new fleet pattern: AIKit, BackendKit, ShikkiMCP, shi-qa and
    // shikki-plugin-api already consume this product the same way.
    dependencies: [
        .package(url: "https://github.com/obyw-one/CoreKit.git", from: "0.13.0"),
    ],
    targets: [
        // Leaf package: Foundation only. Zero ShiKit / shikki-monorepo deps.
        // Contains the canonical async subprocess primitives extracted from
        // Sources/ShiKit/Shell/ per features/shellkit-hoist-2026-06-04.md W1.
        .target(name: "ShellKit"),
        .testTarget(
            name: "ShellKitTests",
            dependencies: [
                "ShellKit",
                // TEST TARGET ONLY — see the `dependencies:` note above. Every
                // scratch directory in this suite is created and removed through
                // `TestScratch`; `NSTemporaryDirectory()` is not used, and
                // `ShellKitTests.swift`'s teardown asserts the removal happened.
                .product(name: "CoreKitTestSupport", package: "CoreKit"),
            ]
        ),
    ]
)
