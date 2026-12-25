import CoreKitTestSupport
import Foundation
import Testing

/// `ShellKitDocs` may not ask for more tests than its two files declare.
///
/// WHY THIS EXISTS. `7fe252d` appended the new `ShellKitWorkTracking` scope with
/// `expected_test_min = 17` and, in the same edit, changed `ShellKitDocs` from 16
/// to 17 while adding no doc test at all. The 17 belonged to the new scope.
/// `ShellKitDocs` then had a floor one above its real population, so kagami
/// refused to certify it: all 16 tests PASS and the runner still exits 2,
/// reported as `verdict=no_tests 16/16`. It reads as a DocC or runner fault and
/// is neither — the registry asked for a test that does not exist.
///
/// A floor is a contract and must never be LOWERED to make a gate pass. It must
/// also never be raised above what the suite can deliver, because then the gate
/// cannot pass at all and the red names the wrong culprit.
///
/// WHY THERE IS NO GENERAL RULE HERE, measured rather than assumed. The obvious
/// ratchet — "no scope's floor exceeds the `@Test` count of its declared files"
/// — is FALSE for this registry, and reds two correct scopes: `ShellKit`
/// declares 8 files holding 20 tests and legitimately runs 43;
/// `ShellKitDetached` declares 2 files holding 2 and runs 11. kagami expands a
/// declared file to its whole DIRECTORY and filters by `type_patterns`, so the
/// file list is a pointer, not a population. Only a scope whose `type_patterns`
/// name exactly the suites in its own files — `ShellKitDocs` is one — can be
/// checked without running kagami, and a ratchet that reds correct code is worse
/// than none.
@Suite("the ShellKitDocs floor matches the tests it declares")
struct KagamiScopeFloorRatchetTests {
    private static let declaredFiles = [
        "DocumentationSnippetTests.swift",
        "DocumentationFenceRatchetTests.swift",
    ]

    private static func registryLines() throws -> [String] {
        let url = TestPackagePaths.packageRoot()
            .appending(path: ".kagami", directoryHint: .isDirectory)
            .appending(path: "scopes.override.toml")
        return try String(contentsOf: url, encoding: .utf8).components(separatedBy: .newlines)
    }

    /// The `expected_test_min` of one named scope, read from its own block.
    private static func floor(ofScope name: String) throws -> Int? {
        var inScope = false
        for raw in try registryLines() {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line == "[[scopes]]" { inScope = false }
            if line == "name = \"\(name)\"" { inScope = true }
            if inScope, line.hasPrefix("expected_test_min = ") {
                return Int(line.dropFirst(20).trimmingCharacters(in: .whitespaces))
            }
        }
        return nil
    }

    private static func declaredTestCount() throws -> Int {
        let testsRoot = TestPackagePaths.packageRoot()
            .appending(path: "Tests", directoryHint: .isDirectory)
        var total = 0
        for name in declaredFiles {
            guard let url = FileManager.default
                .enumerator(at: testsRoot, includingPropertiesForKeys: nil)?
                .compactMap({ $0 as? URL })
                .first(where: { $0.lastPathComponent == name })
            else {
                Issue.record("declared file \(name) is not in the test tree")
                continue
            }
            total += try String(contentsOf: url, encoding: .utf8)
                .components(separatedBy: .newlines)
                .count { $0.trimmingCharacters(in: .whitespaces).hasPrefix("@Test") }
        }
        return total
    }

    @Test("ShellKitDocs asks for exactly the 16 tests its two files declare")
    func docsFloorMatchesItsPopulation() throws {
        let declared = try Self.declaredTestCount()
        #expect(declared == 16, "the two declared files hold \(declared) tests, not 16")
        #expect(
            try Self.floor(ofScope: "ShellKitDocs") == declared,
            """
            ShellKitDocs' floor is not its population (\(declared)). A floor above \
            it makes kagami exit non-zero while every test passes, which is \
            reported as a DocC or runner fault instead of a registry one.
            """
        )
    }
}
