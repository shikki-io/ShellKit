import Foundation

// MARK: - ShellCommandResult

/// Immutable result of a shell command execution.
public struct ShellCommandResult: Sendable {
    public let exitCode: Int32
    public let stdout: Data
    public let stderr: Data
    public let duration: TimeInterval

    public init(exitCode: Int32, stdout: Data, stderr: Data, duration: TimeInterval) {
        self.exitCode = exitCode
        self.stdout = stdout
        self.stderr = stderr
        self.duration = duration
    }

    /// Convenience: stdout decoded as UTF-8, trimmed.
    public var stdoutString: String {
        (String(data: stdout, encoding: .utf8) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Convenience: stderr decoded as UTF-8, trimmed.
    public var stderrString: String {
        (String(data: stderr, encoding: .utf8) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

// MARK: - ShellError

public enum ShellError: Error, Sendable {
    /// Process exceeded the timeout; was SIGKILLed.
    case timeout(args: [String], limit: TimeInterval)
    /// Process failed to launch (posix_spawn error).
    case launchFailed(args: [String], underlying: String)
    /// The platform has no way to run a child process, so the call was REFUSED rather than faked.
    ///
    /// iOS, tvOS, watchOS and visionOS have no `Process`, no `posix_spawn`, no `fork` and no shell
    /// to run: a sandboxed app cannot spawn anything. ShellKit still COMPILES there, so a package
    /// that merely links it builds, and every entry point that would have launched something throws
    /// this instead. Never a silent no-op — a shell call that quietly returns success is a lie that
    /// surfaces far from its cause.
    case unsupportedPlatform(args: [String], platform: String)
}

// MARK: - ShellPlatform

/// The platform a refusal names, so an error says WHERE it was refused and not merely that it was.
public enum ShellPlatform {
    public static var current: String {
        #if os(macOS)
            return "macOS"
        #elseif os(Linux)
            return "Linux"
        #elseif os(iOS)
            return "iOS"
        #elseif os(tvOS)
            return "tvOS"
        #elseif os(watchOS)
            return "watchOS"
        #elseif os(visionOS)
            return "visionOS"
        #else
            return "this platform"
        #endif
    }
}

// MARK: - ShellStreamOptions

/// The settings of a streaming run. The defaults match ``ShellExecutorProtocol/run(_:cwd:env:timeout:stdin:)``.
public struct ShellStreamOptions: Sendable {
    public var cwd: String?
    public var env: [String: String]?
    public var timeout: TimeInterval
    public var stdin: Data?
    /// Called on a dispatch source thread per chunk. Keep it cheap: a slow sink stalls the drain.
    public var onStdout: (@Sendable (Data) -> Void)?
    /// Same contract as ``onStdout``.
    public var onStderr: (@Sendable (Data) -> Void)?

    public init(
        cwd: String? = nil,
        env: [String: String]? = nil,
        timeout: TimeInterval = 10,
        stdin: Data? = nil,
        onStdout: (@Sendable (Data) -> Void)? = nil,
        onStderr: (@Sendable (Data) -> Void)? = nil
    ) {
        self.cwd = cwd
        self.env = env
        self.timeout = timeout
        self.stdin = stdin
        self.onStdout = onStdout
        self.onStderr = onStderr
    }
}

// MARK: - ShellExecutorProtocol

public protocol ShellExecutorProtocol: Sendable {
    /// Execute a command.
    ///
    /// - Parameters:
    ///   - args: Full argument list, e.g. `["git", "-C", path, "status"]`.
    ///           The first element is looked up via `/usr/bin/env`.
    ///   - cwd:  Working directory; nil = inherit caller's.
    ///   - env:  Extra environment variables merged into the current process env.
    ///   - timeout: Hard wall-clock limit in seconds. Process is SIGTERMed then
    ///              SIGKILLed after the grace period if it does not exit.
    ///   - stdin: Optional data to pipe into the process's stdin.
    /// - Returns: ``ShellCommandResult`` on success (any exit code, including non-zero).
    /// - Throws: ``ShellError/timeout(args:limit:)`` if the process exceeds `timeout`;
    ///           ``ShellError/launchFailed(args:underlying:)`` if `posix_spawn` fails.
    func run(
        _ args: [String],
        cwd: String?,
        env: [String: String]?,
        timeout: TimeInterval,
        stdin: Data?
    ) async throws -> ShellCommandResult

    /// Execute a command, delivering stdout/stderr chunks AS THEY ARRIVE.
    ///
    /// Same guarantees as ``run(_:cwd:env:timeout:stdin:)`` — timeout,
    /// SIGTERM/SIGKILL escalation, concurrency cap — plus live output, so a
    /// caller that needs to re-emit a long-running process does not have to
    /// drop to a raw `Process` and lose all of them.
    ///
    /// Sinks are called on a dispatch source thread and MUST be cheap: a slow
    /// sink stalls the drain and re-introduces the pipe-deadlock class.
    func runStreaming(_ args: [String], options: ShellStreamOptions) async throws -> ShellCommandResult
}

// MARK: - Default conformance

extension ShellExecutorProtocol {

    /// Default: ignore the sinks and delegate to ``run(_:cwd:env:timeout:stdin:)``.
    ///
    /// **This delegates the OPPOSITE way to `TimedShellExecutor`, on purpose.**
    /// one?"* — in the real executor, yes:
    ///
    ///     TimedShellExecutor.run  ->  runStreaming(… sinks: nil)
    ///     ShellExecutorProtocol.runStreaming  ->  run(…)      ← here
    ///
    /// The directions differ because the PRIMITIVE differs. In
    /// `TimedShellExecutor`, streaming is the general case and `run` is the
    /// specialisation with no sinks, so `run` delegates down to it.
    ///
    /// In this extension there is no streaming implementation to delegate to —
    /// the conformer supplied only `run`. Delegating to `runStreaming` here
    /// would call THIS default again and **recurse until the stack dies**.
    /// `run` stays the single bare requirement precisely so that fallback
    /// always terminates.
    ///
    /// The same reason rules out giving `run` a default that calls
    /// `runStreaming`: a conformer implementing NEITHER would compile and then
    /// recurse at runtime, and the compiler could not catch it. One required
    /// primitive, one direction of fallback.
    ///
    /// WHY A DEFAULT AND NOT A BARE REQUIREMENT. Adding `runStreaming` to the
    /// protocol is a SOURCE-BREAKING change for every existing conformer, and
    /// the fleet has several — `ParityStubExecutor`, `StubShellExecutor`,
    /// `StubResolvedBinaryExecutor` and others, all test doubles in shikki.
    /// Every one of them would have stopped compiling on a `from: "0.1.0"`
    /// dependency, i.e. a version range they already accept: a breaking change
    /// delivered silently inside a permitted range.
    ///
    /// With this default a conformer keeps compiling and simply does not
    /// stream — correct for a test double, which has no live output to emit.
    /// `TimedShellExecutor` overrides it with the real implementation.
    public func runStreaming(_ args: [String], options: ShellStreamOptions) async throws -> ShellCommandResult {
        try await run(args, cwd: options.cwd, env: options.env, timeout: options.timeout, stdin: options.stdin)
    }
}

// MARK: - Call shape before 0.13.0

extension ShellExecutorProtocol {

    /// The call shape `runStreaming` had on the protocol up to 0.12.1, kept so a caller holding an
    /// `any ShellExecutorProtocol` keeps compiling. It forwards into ``runStreaming(_:options:)``.
    ///
    /// 0.13.0 replaced the protocol requirement with `runStreaming(_:options:)` and dropped this shape from the
    /// protocol, which broke every call made through the existential (shi-qa's Go runner among them) while the
    /// release notes said "no API change". This is a caller convenience and not a requirement, so a conformer
    /// implements nothing new, and `TimedShellExecutor`'s own overloads still win on the concrete type.
    ///
    /// The sinks have no defaults on purpose: a call that names neither would otherwise be ambiguous with
    /// ``run(_:cwd:env:timeout:stdin:)``.
    ///
    /// Seven parameters is the shape being kept source-compatible, not a design choice.
    public func runStreaming( // swiftlint:disable:this function_parameter_count
        _ args: [String],
        cwd: String?,
        env: [String: String]?,
        timeout: TimeInterval,
        stdin: Data?,
        onStdout: (@Sendable (Data) -> Void)?,
        onStderr: (@Sendable (Data) -> Void)?
    ) async throws -> ShellCommandResult {
        try await runStreaming(
            args,
            options: ShellStreamOptions(
                cwd: cwd, env: env, timeout: timeout, stdin: stdin, onStdout: onStdout, onStderr: onStderr))
    }
}
