//
//  ChildProcess.swift
//  ShellKit
//
//  The child, configured and not launched: launch plan, working directory,
//  environment. Extracted from `TimedShellExecutor.makeProcess` in 0.11.0 when
//  `TerminalProcess` needed the same three decisions.
//
//  It is a free function rather than a second copy for the reason the brief for
//  this release states as a rule — "reuse the existing spawn core; no second
//  pipeline". The three decisions here are where the drift would have been
//  invisible: a `TerminalProcess` with its own env merge would have REPLACED
//  the parent's environment instead of merging over it (the bug the comment
//  below names), and nothing would have failed to compile.
//

import Foundation

/// What to launch: argv, where, and with what added to the environment.
///
/// The three travel together through `makeChildProcess`, `spawnAndWait` and
/// ``TerminalProcess``, so they are one value rather than three parameters
/// repeated at every hop. The public `run` / `runStreaming` surface still takes
/// them separately — that is the ergonomic spelling a call site wants — and
/// bundles them here, once, on the way in.
struct ChildSpec: Sendable {
    /// argv. An absolute `args[0]` is exec'd directly; a bare name goes through
    /// the platform's lookup.
    let args: [String]
    /// Working directory; `nil` inherits the caller's.
    let cwd: String?
    /// Extra variables, merged OVER the parent's environment — never replacing it.
    let env: [String: String]?

    init(args: [String], cwd: String? = nil, env: [String: String]? = nil) {
        self.args = args
        self.cwd = cwd
        self.env = env
    }
}

/// Configure a child from a ``ChildSpec``.
///
/// What it does NOT do: wire stdin/stdout/stderr, or launch. Those differ by
/// run shape and are the caller's business —
///
///   * ``TimedShellExecutor`` gives the child pipes it drains concurrently, and
///     `/dev/null` for a `nil` stdin.
///   * ``DetachedProcess`` gives it the null device or a file, never a pipe.
///   * ``TerminalProcess`` gives it nothing, which is how Foundation inherits
///     the caller's own fd 0/1/2 — the one deliberate inheritance in the kit.
///
/// See ``TimedShellExecutor/launchPlan(for:)`` for why absolute-versus-bare is
/// load-bearing on macOS: `/usr/bin/env` is SIP-restricted, and the kernel
/// strips every `DYLD_*` from a restricted process's environment, so a child
/// launched THROUGH it can never receive them whatever `env` said.
func makeChildProcess(_ spec: ChildSpec) -> Process {
    let process = Process()
    let plan = TimedShellExecutor.launchPlan(for: spec.args)
    process.executableURL = URL(fileURLWithPath: plan.executable)
    process.arguments = plan.arguments

    if let cwd = spec.cwd {
        process.currentDirectoryURL = URL(fileURLWithPath: cwd)
    }

    // A non-nil `environment` REPLACES the parent's, so extras are merged over
    // a copy of it rather than assigned on their own. Assigning `env` directly
    // would hand the child a two-entry environment with no PATH, no HOME and no
    // TERM — which a terminal-attached child notices immediately and a captured
    // one notices only sometimes.
    if let extraEnv = spec.env, !extraEnv.isEmpty {
        var merged = ProcessInfo.processInfo.environment
        for (key, value) in extraEnv {
            merged[key] = value
        }
        process.environment = merged
    }
    return process
}
