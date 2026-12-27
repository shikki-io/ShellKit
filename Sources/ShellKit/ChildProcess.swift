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
/// How a child's environment is built from ``ChildSpec/env``.
///
/// The default is ``merge``, which is what every caller did before this type
/// existed, so adding the mode changed no behaviour anywhere.
public enum ChildEnvironmentMode: Sendable, Equatable {
    /// `env` is merged OVER a copy of the parent's environment, so the child
    /// keeps PATH, HOME and TERM. Right for a tool the host runs on its own
    /// behalf.
    case merge

    /// `env` IS the child's whole environment — the parent's is not inherited
    /// at all, not even PATH.
    ///
    /// This exists for a child the host does not trust with its own
    /// environment: a plugin binary receiving a sanitized env must not also
    /// receive the host's tokens, broker sockets and credentials merely
    /// because nobody listed them. Merging cannot express that, because the
    /// unsafe variables are the ones the caller never names.
    ///
    /// The caller owns the consequences: a child launched this way has no
    /// PATH, so ``ChildSpec/args`` must start with an ABSOLUTE executable —
    /// a bare name has nowhere to be looked up.
    case replace
}

struct ChildSpec: Sendable {
    /// argv. An absolute `args[0]` is exec'd directly; a bare name goes through
    /// the platform's lookup.
    let args: [String]
    /// Working directory; `nil` inherits the caller's.
    let cwd: String?
    /// The variables, read according to ``envMode``. `nil` inherits the
    /// parent's environment untouched whatever the mode says — "no opinion"
    /// is not the same request as "an empty environment".
    let env: [String: String]?
    /// Whether ``env`` is merged over the parent's or IS the whole environment.
    let envMode: ChildEnvironmentMode

    init(
        args: [String], cwd: String? = nil, env: [String: String]? = nil,
        envMode: ChildEnvironmentMode = .merge
    ) {
        self.args = args
        self.cwd = cwd
        self.env = env
        self.envMode = envMode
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
// WHY: everything below builds a Foundation Process, which does not exist off macOS/Linux; the types above are plain data and stay.
#if os(macOS) || os(Linux)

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

    // WHY: Foundation's `environment` is all-or-nothing, so `.merge` must assign a merged COPY of the parent's — the extras alone would leave the child with no PATH, HOME or TERM.
    if let requestedEnv = spec.env {
        switch spec.envMode {
        case .merge:
            if !requestedEnv.isEmpty {
                var merged = ProcessInfo.processInfo.environment
                for (key, value) in requestedEnv {
                    merged[key] = value
                }
                process.environment = merged
            }
        case .replace:
            // WHY: assigned even when empty — an empty REPLACE is a child with no environment at all, which is a stated request and not an oversight.
            process.environment = requestedEnv
        }
    }
    return process
}

#endif
