import CoreKitTestSupport
import Foundation
import Testing

@testable import ShellKit

/// The shrink-only ratchet on `@unchecked` `Sendable` (spec 610d808a, BR-LS-05),
/// measured on ShellKit's own tree, Sources AND Tests.
///
/// WHY SHELLKIT HAS ITS OWN LOCK BOX, when the spec makes CoreKit's
/// `LockedState` the fleet's one primitive: BR-LS-04. ShellKit's LIBRARY target
/// does not depend on CoreKit — the only CoreKit edge in `Package.swift` is the
/// test target's `CoreKitTestSupport` — and a package must not gain that
/// dependency for a lock box. So the box ShellKit already had (`LockedBox`) is
/// rebuilt the way CoreKit's is: the platform's own `Sendable` lock in
/// `Platform/PlatformLock.swift`, state reachable only through the lock, and
/// a `Sendable` claim the compiler checks. Rule 2 below therefore names
/// `LockedBox.swift` as the ONE canonical box in this package, and forbids a
/// second.
///
/// WHY A COUNT **AND** AN ALLOWANCE LIST: a bare number tells the next reader
/// nothing, so the first person who needs a conformance raises it
/// ([[ratchet-baselines-are-contracts-never-raise-one-to-fit-your-change]]).
///
/// WHY THE NEEDLE IS ASSEMBLED FROM PIECES, and why no string literal below
/// spells a declaration keyword next to a box name: CoreKit's first version of
/// this suite matched itself by BOTH rules (spec 610d808a rev 2, defect 1).
@Suite("@unchecked Sendable is shrink-only (spec 610d808a)")
struct UncheckedSendableRatchetTests {

    // MARK: - The contract

    /// Every conformance allowed to survive, with the reason it cannot be
    /// converted. To retire an entry: convert the type, delete the line, lower
    /// `baseline`.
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

    /// Measured 2026-12-03 after the W4 conversions took ShellKit from 5 real
    /// conformances to 1. It may only go down.
    static let baseline = 1

    // MARK: - Rules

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

    /// A stale allowance keeps the baseline propped up for a file that no
    /// longer has the problem — how a ratchet silently stops ratcheting.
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

    /// BR-LS-02, ratchet rule 2. ShellKit's tests used to declare a private
    /// lock box named after the stdlib primitive this epic is about
    /// (`RunStreamingTests.swift:95`). One box per package, and here it is
    /// `LockedBox`.
    @Test("no second lock box is declared anywhere in the package")
    func noSecondLockBox() throws {
        let names = ["LockedState", "LockedBox", "Locked", "Protected", "Guarded", "Synchronized", "Mutex"]
        let pattern = try NSRegularExpression(
            pattern: "(final\\s+)?(class|struct|actor)\\s+(" + names.joined(separator: "|") + ")\\b"
        )

        var offenders: [String] = []
        for file in try Self.swiftFiles() where file.relative != Self.canonicalBox {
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
            a second lock box is declared. ShellKit ships exactly one, at \(Self.canonicalBox);
            everything else consumes it.
            \(offenders.joined(separator: "\n"))
            """
        )
    }

    /// The box has to hold its own end of the bargain, or this wave is a
    /// rename: `LockedBox` must be `Sendable` WITHOUT the escape hatch.
    @Test("LockedBox itself claims Sendable without @unchecked")
    func theBoxIsCheckedSendable() throws {
        let source = try String(
            contentsOf: Self.packageRoot().appending(path: Self.canonicalBox),
            encoding: .utf8
        )
        // Matched without the declaration keyword, so this literal is not a
        // declaration-shaped line for rule 2.
        let declaration = source
            .split(separator: "\n")
            .first { !Self.isComment(String($0)) && $0.contains("LockedBox<Value: Sendable>") }
        let line = try #require(declaration, "LockedBox's declaration has moved, or lost its Sendable bound on Value")
        #expect(line.contains(": Sendable {"), "LockedBox must declare Sendable: \(line)")
        #expect(!line.contains(Self.needle), "LockedBox may not use the escape hatch it replaces: \(line)")
    }

    // MARK: - Scanning

    static let canonicalBox = "Sources/ShellKit/LockedBox.swift"

    /// Assembled, never written whole, so this file does not match its own scan.
    static let needle = "@un" + "checked Sendable"

    struct Conformance {
        let path: String
        let line: Int
        let text: String
    }

    /// A conformance is a NON-COMMENT line naming the attribute after a colon —
    /// i.e. in an inheritance clause (the spec §0.1 unit). ShellKit's sources
    /// discuss `@unchecked` in prose at length; an unanchored grep counts those.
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
                    .replacingOccurrences(of: root.standardizedFileURL.path + "/", with: "")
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

    /// CoreKit's path primitive (BR-LS-10), already a dependency of this test
    /// target through `CoreKitTestSupport` — not a hand-rolled walk upward.
    static func packageRoot() -> URL {
        TestPackagePaths.packageRoot()
    }
}
