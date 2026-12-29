// HostPath.swift — ShellKit
//
// The typed table of host binaries the fleet's lint rule asks for
// (hardcoded_path_construction, swift-lint-fleet-template v0.2.0: "a typed
// table for host binaries — never a slash inside a string literal"). Before
// it, `"/bin/sh"` was spelled out at ~50 sites across ShellKit and its tests;
// every absolute path is now composed once, here, from components joined on
// `PlatformPaths.pathSeparator`.

import Foundation

/// Absolute paths on the host, composed from components rather than spelled
/// as slash-bearing literals.
///
/// The named binaries are the POSIX tools a process library launches. Their
/// locations are the ones macOS and Linux (usrmerge) both provide.
public enum HostPath {
    /// The POSIX shell, `/bin/sh`.
    public static let sh = absolute("bin", "sh")
    /// `/usr/bin/env`, which resolves a bare command name through `PATH`.
    public static let env = absolute("usr", "bin", "env")
    /// `/bin/cat`.
    public static let cat = absolute("bin", "cat")
    /// `/bin/echo`.
    public static let echo = absolute("bin", "echo")
    /// `/bin/sleep`.
    public static let sleep = absolute("bin", "sleep")
    /// `/usr/bin/true`: exits 0 and does nothing else.
    public static let trueCommand = absolute("usr", "bin", "true")
    /// `/usr/bin/false`: exits 1 and does nothing else.
    public static let falseCommand = absolute("usr", "bin", "false")

    /// `/usr/bin/git`.
    public static let git = absolute("usr", "bin", "git")
    /// `/bin/bash`.
    public static let bash = absolute("bin", "bash")
    /// `/bin/rm`.
    public static let rm = absolute("bin", "rm")
    /// `/usr/bin/sudo`.
    public static let sudo = absolute("usr", "bin", "sudo")

    /// The filesystem root, `/`.
    public static var root: String { String(PlatformPaths.pathSeparator) }

    /// An absolute path made of `components`, for example
    /// `absolute("proc", "42", "stat")` is `/proc/42/stat`.
    public static func absolute(_ components: String...) -> String {
        root + components.joined(separator: root)
    }
}

extension HostPath {
    /// The host binaries this package and its callers launch, as ONE enumerable
    /// table: name -> absolute path on THIS platform.
    ///
    /// `CaseIterable` is the point. The named constants above cannot be walked, so
    /// nothing could assert that what the table claims is actually on the machine.
    /// With cases, `allCases` gives a test that every fixed location really exists
    /// here — a table of paths nobody verifies is a list of guesses.
    ///
    /// ## A fixed path is NOT the answer for every tool
    ///
    /// `path` is nil when the tool has no fixed home on this platform, and that is
    /// a deliberate refusal rather than a gap:
    ///
    ///   - `launchctl` and `codesign` are macOS-only. On Linux they do not exist,
    ///     and inventing `/usr/bin/codesign` there would hand a caller a path that
    ///     cannot run.
    ///   - `zsh` ships at `/bin/zsh` on macOS, but on Linux it is a package that may
    ///     live at `/usr/bin/zsh` or be absent entirely.
    ///
    /// Tools installed by a package manager — `claude`, `swiftlint`, `nats-server`,
    /// `go`, `pg_config` — are NOT in this table at all, and must not be added.
    /// Their location varies by machine (`/usr/local/bin` on Intel Homebrew,
    /// `/opt/homebrew/bin` on Apple Silicon, `~/.local/bin`, a distro package dir),
    /// so a constant would be wrong on most hosts. ``ExecutableResolver/resolve(_:searchPath:)``
    /// answers those by searching `PATH`, which is the honest mechanism.
    public enum Tool: String, CaseIterable, Sendable {
        case sh, env, cat, echo, sleep, git, bash, rm, sudo, zsh, launchctl, codesign
        case trueCommand = "true"
        case falseCommand = "false"

        /// The absolute path on THIS platform, or nil when the tool has no fixed
        /// location here. Resolve a nil through ``ExecutableResolver``.
        public var path: String? {
            switch self {
            case .sh: HostPath.sh
            case .env: HostPath.env
            case .cat: HostPath.cat
            case .echo: HostPath.echo
            case .sleep: HostPath.sleep
            case .git: HostPath.git
            case .bash: HostPath.bash
            case .rm: HostPath.rm
            case .sudo:
                #if os(macOS)
                    HostPath.sudo
                #elseif os(Linux)
                    nil
                #else
                    nil
                #endif
            case .trueCommand: HostPath.trueCommand
            case .falseCommand: HostPath.falseCommand
            case .zsh:
                #if os(macOS)
                    HostPath.absolute("bin", "zsh")
                #elseif os(Linux)
                    nil
                #else
                    nil
                #endif
            case .launchctl:
                #if os(macOS)
                    HostPath.absolute("bin", "launchctl")
                #elseif os(Linux)
                    nil
                #else
                    nil
                #endif
            case .codesign:
                #if os(macOS)
                    HostPath.absolute("usr", "bin", "codesign")
                #elseif os(Linux)
                    nil
                #else
                    nil
                #endif
            }
        }

        /// The path as a file URL, or nil when the tool has no fixed location here.
        public var url: URL? { path.map { URL(fileURLWithPath: $0) } }

        /// The tool's name as the host spells it (`true`, not `trueCommand`).
        public var commandName: String { rawValue }
    }
}
