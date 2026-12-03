import CoreKitTestSupport
import Foundation
import Testing

@testable import ShellKit

@Suite("@unchecked Sendable is shrink-only (spec 610d808a)")
struct UncheckedSendableRatchetTests {

    static let allowances: [String: String] = [
        "Sources/ShellKit/PipeReading.swift":
            """
            `WindowsPipeReader` stores a raw Win32 HANDLE — a non-Sendable OS \
            object held for the reader's lifetime (BR-LS-06 reason 3, the \
            Windows analogue of a non-Sendable Apple object). Its soundness is \
            the single-reader contract documented on the type, not a lock. It \
            lives under `#if os(Windows)`, which no toolchain in the fleet has \
            compiled (backlog afb8cd83), so a conversion here could not be \
            proven and is deliberately not attempted blind.
            """,
    ]

    static let baseline = 1

    @Test("the count of @unchecked Sendable conformances never exceeds the baseline")
    func countIsAtOrBelowBaseline() throws {
        let found = try Self.conformances()
        #expect(
            found.count <= Self.baseline,
            """
            \(found.count) @unchecked Sendable conformances, baseline \(Self.baseline).
            A baseline is a contract: convert the type, or — if it is one of the admitted
            irreducible shapes — add it to `allowances` WITH its reason in the same commit.
            Found:
            \(found.map { "  \($0.path):\($0.line)  \($0.text)" }.joined(separator: "\n"))
            """
        )
    }

    @Test("every surviving conformance is a named allowance, not an unexplained one")
    func everySurvivorIsNamed() throws {
        let unexplained = try Self.conformances().filter { Self.allowances[$0.path] == nil }
        #expect(
            unexplained.isEmpty,
            """
            these conformances survive with no recorded reason:
            \(unexplained.map { "  \($0.path):\($0.line)  \($0.text)" }.joined(separator: "\n"))
            """
        )
    }

    @Test("every allowance names an existing path that still has the conformance, with a reason")
    func noStaleAllowance() throws {
        let root = Self.packageRoot()
        let live = Set(try Self.conformances().map(\.path))
        for (path, reason) in Self.allowances {
            #expect(!reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, "allowance \(path) carries no reason")
            #expect(
                FileManager.default.fileExists(atPath: root.appending(path: path).path),
                "allowance names \(path), which does not exist — delete the entry"
            )
            #expect(
                live.contains(path),
                "allowance for \(path) is STALE: the conformance is gone. Delete the entry and lower `baseline`."
            )
        }
    }

    @Test("no second lock box is declared anywhere in the package")
    func noSecondLockBox() throws {
        let names = ["LockedState", "LockedBox", "Locked", "Protected", "Guarded", "Synchronized", "Mutex"]
        let pattern = try NSRegularExpression(
            pattern: "(final\\s+)?(class|struct|actor)\\s+(" + names.joined(separator: "|") + ")\\b"
        )

        var offenders: [String] = []
        for file in try Self.swiftFiles() {
            for (number, line) in file.lines where !Self.isComment(line) {
                let range = NSRange(line.startIndex..., in: line)
                if pattern.firstMatch(in: line, range: range) != nil {
                    offenders.append("\(file.relative):\(number)  \(line.trimmingCharacters(in: .whitespaces))")
                }
            }
        }
        #expect(
            offenders.isEmpty,
            """
            a lock box is declared in ShellKit. The lock primitive is CoreKit's LockedState.
            \(offenders.joined(separator: "\n"))
            """
        )
    }

    @Test("ShellKit uses no raw lock primitive: state is guarded by CoreKit's LockedState")
    func noRawLockPrimitive() throws {
        let pattern = try NSRegularExpression(
            pattern: "\\b(NSLock|NSRecursiveLock|os_unfair_lock|OSAllocatedUnfairLock|pthread_mutex_t|Mutex<)"
        )
        var offenders: [String] = []
        for file in try Self.swiftFiles() where file.relative.hasPrefix("Sources/") {
            for (number, line) in file.lines where !Self.isComment(line) {
                let range = NSRange(line.startIndex..., in: line)
                if pattern.firstMatch(in: line, range: range) != nil {
                    offenders.append("\(file.relative):\(number)  \(line.trimmingCharacters(in: .whitespaces))")
                }
            }
        }
        #expect(offenders.isEmpty, "raw lock primitive in ShellKit; use CoreKit's LockedState:\n\(offenders.joined(separator: "\n"))")
    }

    static let needle = "@un" + "checked Sendable"

    struct Conformance {
        let path: String
        let line: Int
        let text: String
    }

    static func conformances() throws -> [Conformance] {
        var found: [Conformance] = []
        for file in try swiftFiles() {
            for (number, line) in file.lines where !isComment(line) {
                guard let hit = line.range(of: needle),
                    line[line.startIndex..<hit.lowerBound].contains(":")
                else { continue }
                found.append(
                    Conformance(path: file.relative, line: number, text: line.trimmingCharacters(in: .whitespaces)))
            }
        }
        return found
    }

    static func isComment(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        return trimmed.hasPrefix("//") || trimmed.hasPrefix("*") || trimmed.hasPrefix("/*")
    }

    struct SwiftFile {
        let relative: String
        let lines: [(Int, String)]
    }

    static func swiftFiles() throws -> [SwiftFile] {
        let root = packageRoot()
        var files: [SwiftFile] = []
        for directory in ["Sources", "Tests"] {
            let base = root.appending(path: directory, directoryHint: .isDirectory)
            guard let walker = FileManager.default.enumerator(at: base, includingPropertiesForKeys: nil) else {
                continue
            }
            for case let url as URL in walker where url.pathExtension == "swift" {
                let relative = url.standardizedFileURL.path
                    .replacingOccurrences(of: root.standardizedFileURL.path + HostPath.root, with: "")
                let text = try String(contentsOf: url, encoding: .utf8)
                files.append(
                    SwiftFile(
                        relative: relative,
                        lines: text.split(separator: "\n", omittingEmptySubsequences: false)
                            .enumerated()
                            .map { ($0.offset + 1, String($0.element)) }
                    )
                )
            }
        }
        #expect(files.count >= 10, "scanned \(files.count) Swift files — the walk is broken, not the tree clean")
        return files
    }

    static func packageRoot() -> URL {
        TestPackagePaths.packageRoot()
    }
}
