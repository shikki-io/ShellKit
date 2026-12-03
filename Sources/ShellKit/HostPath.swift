// HostPath.swift — ShellKit
//
// The typed table of host binaries the fleet's lint rule asks for
// (hardcoded_path_construction, swift-lint-fleet-template v0.2.0: "a typed
// table for host binaries — never a slash inside a string literal"). Before
// it, `"/bin/sh"` was spelled out at ~50 sites across ShellKit and its tests;
// every absolute path is now composed once, here, from components joined on
// `PlatformPaths.pathSeparator`.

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

    /// The filesystem root, `/`.
    public static var root: String { String(PlatformPaths.pathSeparator) }

    /// An absolute path made of `components`, for example
    /// `absolute("proc", "42", "stat")` is `/proc/42/stat`.
    public static func absolute(_ components: String...) -> String {
        root + components.joined(separator: root)
    }
}
