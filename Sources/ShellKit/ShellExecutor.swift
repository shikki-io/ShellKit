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

/// Runs a command and returns its result. Conformers implement ``run(_:cwd:env:timeout:stdin:)``.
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
    /// - Throws: ``ShellError.timeout`` if the process exceeds `timeout`.
    ///           ``ShellError.launchFailed`` if `posix_spawn` fails.
    func run(
        _ args: [String],
        cwd: String?,
        env: [String: String]?,
        timeout: TimeInterval,
        stdin: Data?
    ) async throws -> ShellCommandResult

    /// Execute a command, delivering stdout and stderr chunks as they arrive.
    ///
    /// Same guarantees as ``run(_:cwd:env:timeout:stdin:)``: timeout, SIGTERM/SIGKILL escalation, concurrency cap.
    func runStreaming(_ args: [String], options: ShellStreamOptions) async throws -> ShellCommandResult
}

// MARK: - Default conformance

extension ShellExecutorProtocol {
    /// Ignores the sinks and delegates to ``run(_:cwd:env:timeout:stdin:)``, so a conformer
    /// that does not stream still compiles and returns the same result.
    public func runStreaming(_ args: [String], options: ShellStreamOptions) async throws -> ShellCommandResult {
        try await run(args, cwd: options.cwd, env: options.env, timeout: options.timeout, stdin: options.stdin)
    }
}
