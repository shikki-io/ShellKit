// HostPathToolTableTests.swift — ShellKit

import Foundation
import Testing

@testable import ShellKit

/// The table claims where host binaries live. These tests check the claim against
/// the machine, because a table of paths nobody verifies is a list of guesses.
@Suite("HostPathToolTable")
struct HostPathToolTableTests {

    /// THE TEST THAT JUSTIFIES `CaseIterable`: every fixed path the table declares
    /// must actually exist and be executable HERE.
    ///
    /// Before `Tool`, the paths were named constants, which cannot be walked — so
    /// no test could ask the machine whether they were right. A wrong location
    /// would surface as a launch failure in whichever caller used it first.
    @Test("every tool with a fixed path on this platform really exists here")
    func declaredPathsExistOnThisHost() {
        let fm = FileManager.default
        for tool in HostPath.Tool.allCases {
            guard let path = tool.path else { continue }
            #expect(
                fm.isExecutableFile(atPath: path),
                "HostPath.Tool.\(tool.rawValue) claims \(path), which is not executable here")
        }
    }

    /// A nil is a REFUSAL, not an oversight: the platform genuinely lacks a fixed
    /// home for that tool, and the caller must go through `ExecutableResolver`.
    @Test("platform-specific tools answer for this platform and refuse elsewhere")
    func platformSpecificToolsRefuseWhereTheyDoNotExist() {
        #if os(macOS)
            #expect(HostPath.Tool.codesign.path != nil, "codesign is a macOS tool")
            #expect(HostPath.Tool.launchctl.path != nil, "launchctl is a macOS tool")
            #expect(HostPath.Tool.zsh.path != nil, "macOS ships zsh at a fixed location")
        #else
            #expect(
                HostPath.Tool.codesign.path == nil,
                "codesign does not exist off macOS — a path here would be unrunnable")
            #expect(HostPath.Tool.launchctl.path == nil, "launchctl is launchd, macOS only")
            #expect(
                HostPath.Tool.zsh.path == nil,
                "zsh is a package on Linux: its location varies, so resolve it through PATH")
        #endif
    }

    /// The POSIX tools are present on every platform this package supports.
    @Test("the universal POSIX tools have a path on every platform")
    func universalToolsAlwaysResolve() {
        for tool in [HostPath.Tool.sh, .env, .cat, .echo, .sleep, .trueCommand, .falseCommand] {
            #expect(tool.path != nil, "\(tool.rawValue) is POSIX-universal and must have a path")
        }
    }

    /// `Tool` must not drift from the named constants it exists beside. Two
    /// spellings of one fact is how a table starts lying.
    @Test("Tool agrees with the named constants")
    func toolAgreesWithTheNamedConstants() {
        #expect(HostPath.Tool.sh.path == HostPath.sh)
        #expect(HostPath.Tool.env.path == HostPath.env)
        #expect(HostPath.Tool.cat.path == HostPath.cat)
        #expect(HostPath.Tool.echo.path == HostPath.echo)
        #expect(HostPath.Tool.sleep.path == HostPath.sleep)
        #expect(HostPath.Tool.git.path == HostPath.git)
        #expect(HostPath.Tool.bash.path == HostPath.bash)
        #expect(HostPath.Tool.rm.path == HostPath.rm)
        #expect(HostPath.Tool.sudo.path == HostPath.sudo)
        #expect(HostPath.Tool.trueCommand.path == HostPath.trueCommand)
        #expect(HostPath.Tool.falseCommand.path == HostPath.falseCommand)
    }

    /// The host spells `true`, not `trueCommand`: the Swift case name is a keyword
    /// workaround and must never reach a command line.
    @Test("commandName is what the host calls the tool")
    func commandNameIsTheHostSpelling() {
        #expect(HostPath.Tool.trueCommand.commandName == "true")
        #expect(HostPath.Tool.falseCommand.commandName == "false")
        for tool in HostPath.Tool.allCases {
            guard let path = tool.path else { continue }
            #expect(
                path.hasSuffix(tool.commandName),
                "\(tool.rawValue) resolves to \(path), which does not end in its command name")
        }
    }

    /// `url` is the same answer in URL form, and nil for the same reasons.
    @Test("url mirrors path")
    func urlMirrorsPath() {
        for tool in HostPath.Tool.allCases {
            if let path = tool.path {
                #expect(tool.url?.path == path)
            } else {
                #expect(tool.url == nil)
            }
        }
    }
}
