import XCTest
@testable import ShellKit

// MARK: - ChildProcessEnvironmentTests
//
// Scope: ShellKitTests
// `ChildSpec.envMode` — W1 of spec a146fcb2. A child the host does not trust
// with its own environment (a plugin binary) must be able to receive ONLY what
// it was handed. Merging cannot express that, because the variables that must
// not travel are precisely the ones the caller never names.
//
// The probe is PATH, which the parent always has and which no test has to set:
// mutating the process environment would be process-global state shared with
// every other test running at the same time.

final class ChildProcessEnvironmentTests: XCTestCase {

    /// Runs `/usr/bin/env` under `spec` and returns the variables it printed.
    private func childEnvironment(_ spec: ChildSpec) throws -> [String: String] {
        let process = makeChildProcess(spec)
        let out = Pipe()
        process.standardOutput = out
        process.standardError = Pipe()
        try process.run()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()

        var parsed: [String: String] = [:]
        let text = String(bytes: data, encoding: .utf8) ?? ""
        for line in text.split(separator: "\n") {
            guard let split = line.firstIndex(of: "=") else { continue }
            parsed[String(line[line.startIndex..<split])] = String(line[line.index(after: split)...])
        }
        return parsed
    }

    // MARK: - T-PB-01 merge keeps the parent's environment and adds the extras

    func testMergeModeChildSeesParentPathAndTheExtras() throws {
        let env = try childEnvironment(
            ChildSpec(args: [HostPath.env], env: ["SHELLKIT_PROBE": "merged"], envMode: .merge))

        XCTAssertEqual(env["SHELLKIT_PROBE"], "merged", "the extra variable must reach the child")
        XCTAssertNotNil(env["PATH"], "merge inherits the parent's PATH")
        XCTAssertGreaterThan(
            env.count, 1, "merge is the parent's environment PLUS the extras, not the extras alone")
    }

    // MARK: - T-PB-02 replace hands over exactly what was named, and nothing else

    func testReplaceModeChildSeesOnlyWhatItWasGiven() throws {
        let env = try childEnvironment(
            ChildSpec(args: [HostPath.env], env: ["SHELLKIT_PROBE": "replaced"], envMode: .replace))

        XCTAssertEqual(env["SHELLKIT_PROBE"], "replaced")
        // WHY: a variable the caller never named is absent though the parent has it — that is what makes a sanitized env for an untrusted child expressible.
        XCTAssertNil(env["PATH"], "replace does not inherit the parent's PATH")
        XCTAssertEqual(
            env, ["SHELLKIT_PROBE": "replaced"],
            "replace means the child's WHOLE environment is what was handed over")
    }

    // MARK: - T-PB-03 the default is merge, so no existing caller changed

    func testDefaultModeIsMergeSoExistingCallersAreUnchanged() throws {
        let withoutMode = try childEnvironment(
            ChildSpec(args: [HostPath.env], env: ["SHELLKIT_PROBE": "default"]))
        let explicitMerge = try childEnvironment(
            ChildSpec(args: [HostPath.env], env: ["SHELLKIT_PROBE": "default"], envMode: .merge))

        XCTAssertEqual(ChildSpec(args: []).envMode, .merge, "the declared default is merge")
        XCTAssertNotNil(withoutMode["PATH"], "a caller that names no mode still inherits PATH")
        XCTAssertEqual(
            withoutMode.keys.sorted(), explicitMerge.keys.sorted(),
            "omitting the mode and asking for merge must be the same call")
    }

    // MARK: - T-PB-03b a nil environment inherits, whatever the mode says

    func testNilEnvironmentInheritsEvenUnderReplace() throws {
        // WHY: "no opinion" is not the request "an empty environment", so a caller that sets the mode but passes nothing does not strip the child bare.
        let env = try childEnvironment(ChildSpec(args: [HostPath.env], env: nil, envMode: .replace))

        XCTAssertNotNil(env["PATH"], "a nil env inherits the parent's, mode notwithstanding")
    }

    // MARK: - T-PB-03c an EMPTY replace really is an empty environment

    func testEmptyReplaceIsAnEmptyEnvironment() throws {
        let env = try childEnvironment(ChildSpec(args: [HostPath.env], env: [:], envMode: .replace))

        XCTAssertTrue(env.isEmpty, "an explicit empty replace is a child with no environment at all")
    }

    // MARK: - T-PB-03d InteractiveProcess carries the mode through

    func testInteractiveProcessPassesTheModeToItsChild() throws {
        let child = try InteractiveProcess(
            executablePath: HostPath.env, environment: ["SHELLKIT_PROBE": "interactive"],
            environmentMode: .replace)
        defer { child.terminate() }

        var printed: [String] = []
        let deadline = Date().addingTimeInterval(5)
        while let line = child.readLineString(deadline: deadline) {
            printed.append(line)
        }

        XCTAssertEqual(
            printed.sorted(), ["SHELLKIT_PROBE=interactive"],
            "the long-lived child is the one a plugin transport uses; its env must be sanitized too")
    }
}
