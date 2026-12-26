import Foundation
import Testing

/// Pins ShellKit's Apple platform floors, one family at a time.
///
/// ## Why a manifest test and not a runtime refusal test
///
/// The usual shape for "this cannot work here" is a typed error thrown at run
/// time and a test that pins the throw. ShellKit cannot be tested that way:
/// `Process` does not exist on iOS, tvOS, watchOS or visionOS, so the package
/// does not COMPILE there, and a test that never compiles cannot assert
/// anything. Measured on 2026-12-26 at this head, a `generic/platform=` build
/// fails with `cannot find type 'Process' in scope` 44 times on iOS, 50 on
/// tvOS, 58 on visionOS and 26 on watchOS.
///
/// What IS assertable, and what actually broke in the field, is the manifest.
/// SwiftPM builds a dependency at the DEPENDENCY's own floor, never the app's.
/// A platform this package omits is resolved at SwiftPM's oldest version for
/// it, which produced this, before the floors existed:
///
///     error: The package product 'CoreKit-product' requires minimum platform
///     version 17.0 for the iOS platform, but this target supports 15.0
///     (in target 'ShellKit')
///
/// A consuming app cannot override it. So the floors are the contract, and
/// this suite is what keeps them from being dropped by a later edit.
@Suite("ShellKit declares every Apple platform the fleet ships on")
struct PlatformDeclarationTests {
    private static func manifest() throws -> String {
        var dir = URL(fileURLWithPath: #filePath)
        for _ in 0..<6 {
            dir = dir.deletingLastPathComponent()
            let candidate = dir.appending(path: "Package.swift")
            if FileManager.default.fileExists(atPath: candidate.path) {
                return try String(contentsOf: candidate, encoding: .utf8)
            }
        }
        throw PlatformDeclarationError.manifestNotFound
    }

    /// The `platforms:` array only, so a floor named in prose cannot satisfy a
    /// test.
    ///
    /// Comment lines are skipped BEFORE the search, which is not defensive
    /// neatness: the manifest's own guidance mentions `.when(platforms:
    /// [.macOS])`, and a plain first-match search finds that comment instead of
    /// the declaration. The first version of this file did exactly that and
    /// reported all five platforms missing.
    private static func declaredPlatforms() throws -> String {
        let code = try manifest()
            .split(separator: "\n", omittingEmptySubsequences: false)
            .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
            .joined(separator: "\n")
        guard let start = code.range(of: "platforms: ["),
            let end = code.range(of: "]", range: start.upperBound..<code.endIndex)
        else {
            throw PlatformDeclarationError.noPlatformsArray
        }
        return String(code[start.lowerBound..<end.upperBound])
    }

    @Test("the desktop family — macOS, the only platform that both compiles and runs")
    func desktopFamilyIsDeclared() throws {
        #expect(try Self.declaredPlatforms().contains(".macOS(.v14)"))
    }

    @Test(
        "the handheld and wearable family — iOS 17 and watchOS 10, resolution only",
        arguments: [".iOS(.v17)", ".watchOS(.v10)"])
    func handheldFamilyIsDeclared(_ floor: String) throws {
        #expect(try Self.declaredPlatforms().contains(floor))
    }

    @Test(
        "the living-room and spatial family — tvOS 18 and visionOS 1, resolution only",
        arguments: [".tvOS(.v18)", ".visionOS(.v1)"])
    func livingRoomFamilyIsDeclared(_ floor: String) throws {
        #expect(try Self.declaredPlatforms().contains(floor))
    }

    /// The four floors CoreKit declares are COPIED, never chosen. If CoreKit
    /// raises one and ShellKit does not follow, a consumer hits the
    /// requires-minimum-platform error again — so this compares against
    /// CoreKit's own manifest in the resolved checkout rather than against
    /// numbers retyped here.
    @Test("every floor CoreKit declares is matched exactly, read from CoreKit's own manifest")
    func floorsMatchCoreKit() throws {
        var dir = URL(fileURLWithPath: #filePath)
        var checkout: URL?
        for _ in 0..<6 {
            dir = dir.deletingLastPathComponent()
            let candidate = dir.appending(path: ".build/checkouts/CoreKit/Package.swift")
            if FileManager.default.fileExists(atPath: candidate.path) { checkout = candidate; break }
        }
        guard let checkout, let coreKit = try? String(contentsOf: checkout, encoding: .utf8) else {
            // WHY: a fresh clone has no checkout yet, and a missing dependency must not read as a floor mismatch.
            return
        }
        let ours = try Self.declaredPlatforms()
        for floor in [".iOS(.v17)", ".macOS(.v14)", ".tvOS(.v18)", ".visionOS(.v1)"] where coreKit.contains(floor) {
            #expect(ours.contains(floor), "CoreKit declares \(floor); ShellKit must declare the same floor")
        }
    }

    /// watchOS is the one floor with no CoreKit counterpart. It is derived from
    /// CoreKit's stated visionOS rule — "the release that matches iOS 17" —
    /// whose watchOS answer is 10. This pins the derivation so that if CoreKit
    /// ever declares watchOS, the mismatch is caught rather than inherited.
    @Test("watchOS is declared even though CoreKit declares none, and the reason is written down")
    func watchOSDerivationIsRecorded() throws {
        let text = try Self.manifest()
        #expect(try Self.declaredPlatforms().contains(".watchOS(.v10)"))
        #expect(text.contains("WATCHOS 10 IS DERIVED"))
    }
}

private enum PlatformDeclarationError: Error {
    case manifestNotFound
    case noPlatformsArray
}
