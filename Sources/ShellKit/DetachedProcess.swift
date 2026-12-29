import CoreKit
import Foundation

// MARK: - DetachedProcess

/// Where a detached child's stdout and stderr go. Never a pipe: nobody is
/// reading one, and a full pipe stops the child.
public enum DetachedOutput: Sendable, Equatable {
    /// The platform's null device (`/dev/null`, `NUL` on Windows) — the
    /// dispatcher only cares that the child started.
    case discard
    /// Appended to this file, created if absent. Both streams, one file, so
    /// the interleaving the operator reads matches what the child printed.
    case file(URL)
}

/// A child started and deliberately not awaited.
///
/// ## applied to the file the threads did not name)
///
/// and `PipeReading`. This type is the FOURTH copy of the same pattern in the
/// that finds the next one — so it is swept here rather than left for a fifth
/// thread.
///
/// The verdict matches ``InteractiveProcess`` for the same reason: this owns a
/// live `Process` and a synchronous teardown — SIGTERM, a 2 s grace, SIGKILL —
/// that must complete on every path. An actor would put a suspension point in
/// front of it, and a task cancelled mid-grace leaves the child alive. So the
/// handle and the teardown stay synchronous, and the only mutable state (the
///
#if os(macOS) || os(Linux)

public final class DetachedProcess: Sendable {
    /// How long SIGTERM gets before SIGKILL. Same contract as ``InteractiveProcess``.
    public static let terminationGrace: TimeInterval = 2.0

    private let process: Process
    /// Reap-once latch. Was a `var` behind this type's own `NSLock`.
    private let reapedBox = LockedState(false)

    /// The spawned child's pid. Zero only if the spawn threw.
    public var processIdentifier: Int32 { process.processIdentifier }

    /// Whether the child is still running.
    public var isRunning: Bool { !process.hasExited }

    /// Spawn `args` and return without waiting.
    ///
    /// - Parameters:
    ///   - args: argv. The first element is the executable: an absolute path is
    ///     exec'd directly, a bare name is resolved through ``ExecutableResolver``
    ///     against `PATH`. There is no shell, so no element is ever re-parsed —
    ///     a path with a space or a `$(…)` is an argument, not a command.
    ///   - environment: extra variables merged over the parent's environment.
    ///   - currentDirectory: working directory; nil inherits the parent's.
    ///   - output: where stdout and stderr go (``DetachedOutput``).
    /// - Throws: ``ShellError/launchFailed(args:underlying:)`` when argv is
    ///   empty, the executable cannot be resolved, the output file cannot be
    ///   opened, or `posix_spawn` fails.
    public init(
        _ args: [String],
        environment: [String: String] = [:],
        currentDirectory: String? = nil,
        output: DetachedOutput = .discard
    ) throws {
        let executable = try Self.resolveExecutable(args)
        let sink = try Self.openSink(output, args: args)

        let proc = makeChildProcess(
            ChildSpec(args: [executable] + args.dropFirst(), cwd: currentDirectory, env: environment))
        proc.standardInput = FileHandle.nullDevice
        proc.standardOutput = sink
        proc.standardError = sink
        process = proc

        defer {
            if case .file = output { try? sink.close() }
        }
        do {
            try withCleanChildSignals { try proc.run() }
        } catch {
            throw ShellError.launchFailed(args: args, underlying: "\(error)")
        }
    }

    // MARK: - Spawn inputs, one decision each

    /// An absolute `args[0]` is exec'd as given; a bare name is looked up on
    /// `PATH` through ``ExecutableResolver``. What counts as absolute is the
    /// platform's business (``PlatformPaths/isAbsolute(_:)``), not a `/` test.
    /// Empty argv is a caller error.
    private static func resolveExecutable(_ args: [String]) throws -> String {
        guard let name = args.first, !name.isEmpty else {
            throw ShellError.launchFailed(args: args, underlying: "empty argv")
        }
        if PlatformPaths.isAbsolute(name) { return name }
        guard let found = ExecutableResolver.resolve(name) else {
            throw ShellError.launchFailed(args: args, underlying: "\(name) not found on PATH")
        }
        return found
    }

    /// The handle both streams are pointed at. Never a pipe — see the type's note.
    private static func openSink(_ output: DetachedOutput, args: [String]) throws -> FileHandle {
        switch output {
        case .discard:
            return FileHandle.nullDevice
        case .file(let url):
            let fm = FileManager.default
            try? fm.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            if !fm.fileExists(atPath: url.path) {
                fm.createFile(atPath: url.path, contents: nil)
            }
            guard let handle = try? FileHandle(forWritingTo: url) else {
                throw ShellError.launchFailed(
                    args: args, underlying: "cannot open \(url.path) for writing")
            }
            handle.seekToEndOfFile()
            return handle
        }
    }

    /// The child's exit code, awaited without blocking a cooperative thread.
    /// Returns immediately once the child has already exited.
    ///
    /// not `@concurrent`, and that is a measurement of
    /// this body rather than an omission: the unbounded `waitForExit()` is
    /// ALREADY off any cooperative or actor executor, on a global dispatch
    /// queue, and what remains on the caller's frame is one `exitStatusIfExited`
    /// check before a continuation suspends. A `@MainActor` caller awaiting this
    /// is suspended, never blocked, so an added hop would buy nothing.
    public func exitCode() async -> Int32 {
        if let status = process.exitStatusIfExited { return status }
        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async { [process] in
                continuation.resume(returning: process.waitForExit())
            }
        }
    }

    /// SIGTERM, a grace period, then SIGKILL — `Process.forceKill()` names
    /// what each platform spells differently. Idempotent: a second call on an
    /// exited child does nothing.
    /// - Returns: what actually happened — `.alreadyExited`, `.graceful`, or
    ///   `.hardTerminated`. Discardable, so every existing caller keeps
    ///   compiling, but a caller that cares whether the child ran its cleanup
    ///   can now ask instead of assuming.
    @discardableResult
    public func terminate(grace: TimeInterval = DetachedProcess.terminationGrace) -> ProcessStopOutcome {
        guard reapedBox.claimOnce({}), !process.hasExited else { return .alreadyExited }
        return stopProcess(process, grace: grace)
    }
}

#else

/// Off macOS and Linux there is no child process to detach: no `Process`, no `posix_spawn`, no
/// fork, and a sandboxed app may not spawn one at all. The type EXISTS so a package that merely
/// links ShellKit compiles, and CONSTRUCTION REFUSES — there is deliberately no instance that
/// could sit there quietly doing nothing.
public final class DetachedProcess: Sendable {

    public static let terminationGrace: TimeInterval = 2.0

    public init(
        _ args: [String],
        environment: [String: String] = [:],
        currentDirectory: String? = nil,
        output: DetachedOutput = .discard
    ) throws {
        throw ShellError.unsupportedPlatform(args: args, platform: ShellPlatform.current)
    }

    /// Unreachable: `init` always throws here, so no instance exists to ask. Present because the
    /// type's shape is part of the contract a caller compiles against, and answering the
    /// "nothing is running" value rather than a plausible-looking one.
    public var processIdentifier: Int32 { -1 }

    /// Unreachable, as ``processIdentifier``.
    public var isRunning: Bool { false }

    /// Unreachable, as ``processIdentifier``.
    public func exitCode() async -> Int32 { -1 }
    public func terminate(grace: TimeInterval = DetachedProcess.terminationGrace) -> ProcessStopOutcome {
        .alreadyExited
    }
}

#endif
