//
//  DocumentationFenceRatchetTests.swift
//  ShellKitTests
//
//  "Every example compiles" is a CLAIM. This is the gate that makes it a
//  property.
//
//  `DocumentationSnippetTests.swift` compiles and runs every example. That by
//  itself proves nothing about the CATALOG: the markdown holds its own copy of
//  the code, and a copy drifts. Someone fixes a signature, updates the test
//  because the build told them to, and leaves the article showing an argument
//  label that no longer exists. The doc is then a lie that every gate in the
//  repository reports as green.
//
//  So: every fenced `swift` block in `ShellKit.docc` must be either
//
//    1. VERBATIM a function body from `DocumentationSnippetTests.swift` — the
//       code that is compiled and executed, or
//    2. a `// Before` illustration — raw `Process()` shapes, which appear in
//       the migration page precisely because they are what a reader stops
//       writing. Those must NOT compile as ShellKit API; that is their point.
//
//  Anything else fails, and the failure names the file and the first line of
//  the offending block.
//

import CoreKitTestSupport
import Foundation
import Testing
@testable import ShellKit

@Suite("Documentation fences — the catalog shows the code that is actually compiled")
struct DocumentationFenceRatchetTests {

    /// The catalog, found by asking the filesystem rather than by counting hops.
    ///
    /// A relative path is not an option: it resolves against whatever working
    /// directory the runner happens to use, and that differs between
    /// `swift test`, kagami and Xcode. But chaining
    /// `deletingLastPathComponent()` to climb out of `Tests/ShellKitTests`
    /// hardcodes this file's depth, and `hop_counted_path_resolution` is a lint
    /// ERROR in this fleet for a good reason: move the file one directory and
    /// the walk lands somewhere else in silence. ``TestPackagePaths`` walks up
    /// to the real `Package.swift` marker, so the anchor survives the move.
    private static var catalogDirectory: URL {
        TestPackagePaths.sourcesRoot(ofModule: "ShellKit")
            .appending(path: "ShellKit.docc", directoryHint: .isDirectory)
    }

    /// The compiled snippets, found the same marker-based way.
    private static var snippetFile: URL {
        TestPackagePaths.packageRoot()
            .appending(path: "Tests", directoryHint: .isDirectory)
            .appending(path: "ShellKitTests", directoryHint: .isDirectory)
            .appending(path: "DocumentationSnippetTests.swift", directoryHint: .notDirectory)
    }

    private static func catalogFiles() throws -> [URL] {
        let found = try FileManager.default
            .contentsOfDirectory(at: catalogDirectory, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "md" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        return found
    }

    /// Non-empty lines, each stripped of leading whitespace.
    ///
    /// Comparing this way is deliberate: it tolerates the one difference that
    /// is not drift — a snippet sits indented inside a function in the Swift
    /// file and flush-left inside a fence — while still catching a changed
    /// identifier, argument label, or line.
    private static func normalise(_ source: String) -> [String] {
        source
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    /// Every ```swift fence in `text`, as its inner source.
    private static func swiftFences(in text: String) -> [String] {
        var fences: [String] = []
        var current: [String]?
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if current == nil, trimmed == "```swift" {
                current = []
            } else if current != nil, trimmed == "```" {
                fences.append(current!.joined(separator: "\n"))
                current = nil
            } else if current != nil {
                current?.append(String(line))
            }
        }
        return fences
    }

    @Test("the catalog exists and holds fenced Swift")
    func theCatalogIsThere() throws {
        let files = try Self.catalogFiles()
        #expect(files.count >= 3, "expected the landing page plus both articles")
        let names = Set(files.map(\.lastPathComponent))
        #expect(names.contains("ShellKit.md"))
        #expect(names.contains("ChoosingAProcessAPI.md"))
        #expect(names.contains("MigratingFromProcess.md"))

        let totalFences = try files.reduce(0) { sum, file in
            sum + Self.swiftFences(in: try String(contentsOf: file, encoding: .utf8)).count
        }
        // A fence count of zero would make every other assertion here vacuous.
        #expect(totalFences >= 8, "found \(totalFences) swift fences; the articles should hold at least 8")
    }

    @Test("every swift fence is either compiled code or a labelled `// Before` illustration")
    func everyFenceIsAccountedFor() throws {
        let snippetSource = try String(contentsOf: Self.snippetFile, encoding: .utf8)
        let compiled = Self.normalise(snippetSource)

        for file in try Self.catalogFiles() {
            let text = try String(contentsOf: file, encoding: .utf8)
            for fence in Self.swiftFences(in: text) {
                let lines = Self.normalise(fence)
                guard let first = lines.first else {
                    Issue.record("\(file.lastPathComponent): an empty ```swift fence")
                    continue
                }

                // Case 2: the raw shape a reader is migrating AWAY from.
                if first.hasPrefix("// Before") { continue }

                // Case 1: must appear verbatim inside the compiled snippets.
                let isCompiled = Self.contains(haystack: compiled, needle: lines)
                #expect(
                    isCompiled,
                    """
                    \(file.lastPathComponent): a ```swift fence is neither compiled nor \
                    labelled `// Before`. The catalog and \
                    DocumentationSnippetTests.swift have drifted. First line: \(first)
                    """
                )
            }
        }
    }

    /// Whether `needle`'s lines appear as a contiguous run inside `haystack`.
    private static func contains(haystack: [String], needle: [String]) -> Bool {
        guard !needle.isEmpty, needle.count <= haystack.count else { return false }
        for start in 0...(haystack.count - needle.count)
        where Array(haystack[start..<(start + needle.count)]) == needle {
            return true
        }
        return false
    }

    @Test("the ratchet would actually catch drift")
    func theRatchetCatchesDrift() {
        // The gate above can only be trusted if a changed line really fails it.
        // A fence that no longer matches the compiled code — one argument label
        // altered — must not be found.
        let compiled = Self.normalise("""
            let executor = TimedShellExecutor()
            let result = try await executor.run([HostPath.echo, "hello"], timeout: 5)
            return result.stdoutString
            """)
        let drifted = Self.normalise("""
            let executor = TimedShellExecutor()
            let result = try await executor.run([HostPath.echo, "hello"], deadline: 5)
            return result.stdoutString
            """)
        #expect(Self.contains(haystack: compiled, needle: compiled))
        #expect(!Self.contains(haystack: compiled, needle: drifted))
    }

    /// The script is a copy of obyw-one/shi-archi's fleet tool. An intended update changes the source there,
    /// copies it here and re-pins this digest.
    @Test("the snippet sync script is the unedited copy of the shi-archi tool")
    func syncScriptHasNotDrifted() throws {
        let script = TestPackagePaths.packageRoot()
            .appending(path: "scripts", directoryHint: .isDirectory)
            .appending(path: "sync-doc-snippets.sh", directoryHint: .notDirectory)
        let digest = try Data(contentsOf: script).reduce(UInt64(0xcbf2_9ce4_8422_2325)) {
            ($0 ^ UInt64($1)) &* 0x100_0000_01b3
        }
        #expect(digest == 0x38c1_3171_5a2c_b9d6, "edit the source in obyw-one/shi-archi, not this copy")
    }
}
