
import CoreKitTestSupport
import Foundation
import Testing
@testable import ShellKit

@Suite("Documentation fences — the catalog shows the code that is actually compiled")
struct DocumentationFenceRatchetTests {

    /// The catalog, found by asking the filesystem, not by counting directory hops.
    /// ``TestPackagePaths`` walks up to the real `Package.swift`, so the anchor survives moving this file.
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

    /// Non-empty lines without leading whitespace: a snippet indented in a function matches its flush-left fence,
    /// while a changed identifier, label or line still fails.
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

                if first.hasPrefix("// Before") { continue }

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
            .appending(path: "sync-doc-snippets.swift", directoryHint: .notDirectory)
        let digest = try Data(contentsOf: script).reduce(UInt64(0xcbf2_9ce4_8422_2325)) {
            ($0 ^ UInt64($1)) &* 0x100_0000_01b3
        }
        #expect(digest == 0x7795_8b27_688f_344a, "edit the source in obyw-one/shi-archi, not this copy")
    }
}
