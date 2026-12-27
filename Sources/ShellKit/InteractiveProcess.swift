import CoreKit
import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#elseif canImport(WinSDK)
import WinSDK
#endif

// MARK: - PlatformPaths

/// The path spellings that differ between the platforms this package runs on,
/// named once so no call site carries a literal.
public enum PlatformPaths {
    /// What separates one directory from the next inside a path.
    ///
    /// This is the definition every composed path (`HostPath`, the ratchets)
    /// derives from, so it is the one place the separator is a literal: the
    /// `hardcoded_path_construction` disable below is scoped to that line.
    public static var pathSeparator: Character {
        #if os(Windows)
        return "\\"
        #else
        return "/" // swiftlint:disable:this hardcoded_path_construction
        #endif
    }

    /// What separates one directory from the next inside `PATH`.
    /// `:` everywhere but Windows, where a path can contain a colon (`C:`).
    public static var searchPathSeparator: Character {
        #if os(Windows)
        return ";"
        #else
        return ":"
        #endif
    }

    /// Whether `path` names a location on its own, needing no `PATH` lookup.
    ///
    /// POSIX: a leading `/`. Windows: a drive-qualified path (`C:\tools\x.exe`,
    /// and `C:/tools/x.exe`, which every Windows API accepts) or a UNC share
    /// (`\\host\share\x.exe`). A bare `\x.exe` is drive-relative, not absolute.
    public static func isAbsolute(_ path: String) -> Bool {
        #if os(Windows)
        if path.hasPrefix("\\\\") || path.hasPrefix("//") { return true }  // UNC
        let chars = Array(path)
        guard chars.count >= 3, chars[0].isLetter, chars[1] == ":" else { return false }
        return chars[2] == "\\" || chars[2] == "/" // swiftlint:disable:this hardcoded_path_construction
        #else
        return path.hasPrefix(String(pathSeparator))
        #endif
    }

    /// The process `PATH`.
    ///
    /// Windows environment names are case-insensitive and the block usually
    /// spells this one `Path`, while `ProcessInfo.environment` is an ordinary
    /// case-sensitive Swift dictionary — so a plain `environment["PATH"]`
    /// subscript finds nothing there. This asks the way each platform answers.
    public static func searchPath() -> String? {
        let environment = ProcessInfo.processInfo.environment
        if let path = environment["PATH"] { return path }
        #if os(Windows)
        return environment.first { $0.key.caseInsensitiveCompare("PATH") == .orderedSame }?.value
        #else
        return nil
        #endif
    }

    /// The suffixes a bare name may acquire before it names a program.
    ///
    /// POSIX: none — an executable is executable by its mode bits. Windows:
    /// the ones in `PATHEXT`, which is how `where.exe` and every shell find
    /// `git` when the file on disk is `git.exe`. The empty string is first, so
    /// a name given with its extension is still tried as written.
    public static func executableSuffixes() -> [String] {
        #if os(Windows)
        let environment = ProcessInfo.processInfo.environment
        let pathext = environment.first { $0.key.caseInsensitiveCompare("PATHEXT") == .orderedSame }?.value
            ?? ".COM;.EXE;.BAT;.CMD"
        let suffixes = pathext
            .split(separator: searchPathSeparator)
            .map(String.init)
            .filter { !$0.isEmpty }
        return [""] + suffixes
        #else
        return [""]
        #endif
    }
}

// MARK: - ExecutableResolver

/// Resolves an executable name to an absolute path the way a shell would —
/// so no consumer has to hand-roll the `PATH` probe (shikki-chat-mcp#5,
/// `ChildMCPToolCaller.swift:121`).
public enum ExecutableResolver {
    /// - Parameters:
    ///   - name: an absolute path (returned as-is when executable) or a bare
    ///     name looked up in `searchPath`. On Windows a bare name is also
    ///     tried with each `PATHEXT` suffix, so `git` finds `git.exe`.
    ///   - searchPath: the platform's `PATH`-style list — colon-separated on
    ///     POSIX, semicolon-separated on Windows; the process `PATH` by default.
    /// - Returns: the absolute path, or nil when nothing executable matches.
    public static func resolve(
        _ name: String,
        searchPath: String? = PlatformPaths.searchPath()
    ) -> String? {
        let fm = FileManager.default
        let suffixes = PlatformPaths.executableSuffixes()

        if PlatformPaths.isAbsolute(name) {
            return suffixes
                .map { name + $0 }
                .first { fm.isExecutableFile(atPath: $0) }
        }

        let separator = PlatformPaths.pathSeparator
        for dir in (searchPath ?? "").split(separator: PlatformPaths.searchPathSeparator) where !dir.isEmpty {
            for suffix in suffixes {
                let candidate = "\(dir)\(separator)\(name)\(suffix)"
                if fm.isExecutableFile(atPath: candidate) { return candidate }
            }
        }
        return nil
    }
}

// MARK: - InteractiveProcess

/// A child process spoken to line by line — the primitive behind every
/// JSON-RPC-over-stdio exchange (an MCP server, a language server).
///
/// `TimedShellExecutor.run` is one-shot: it writes stdin once and reads to
/// EOF. A stdio protocol interleaves — send `initialize`, wait for its
/// answer, send the next request — and each step must fail with its own
/// reason. This type owns that shape, and the three things every hand-rolled
/// version got wrong at least once:
///
/// - stderr is drained concurrently into a bounded sink, so a chatty child
///   can neither deadlock the exchange (64 KiB pipe) nor grow our memory;
/// - every read has a deadline, polled, never a bare blocking `read(2)`;
/// - teardown is one function: close stdin, SIGTERM, grace, SIGKILL, and
///   `waitUntilExit` so no zombie is left behind, on every path. On Windows
///   there are no signals, so both steps are `TerminateProcess` — see
///   `Process.forceKill()`.
/// ##
///
/// is deliberately different: **this type is not converted to an actor.**
///
/// It owns a live `Process` and one precise teardown — close stdin, SIGTERM,
/// wait ``terminationGrace``, SIGKILL, `waitForExit` to reap — which must run
/// to completion on EVERY exit path, including cancellation and `deinit`. An
/// actor puts a suspension point in front of that sequence. A task cancelled
/// between SIGTERM and SIGKILL leaves the child alive and unreaped, which is
/// the precise failure this type's own header says it prevents ("so no zombie
/// is left behind, on every path"). `deinit` cannot `await` at all, so an actor
/// could not run teardown from there even if cancellation were not a risk.
///
/// So the resource handle and the teardown stay **synchronous and
/// resource-owning**, and what moved out is the only thing the lock was
/// and the reason for it are stated once. This type holds no lock of its own.
///
#if os(macOS) || os(Linux)

public final class InteractiveProcess: Sendable {
    /// How long SIGTERM gets before SIGKILL.
    public static let terminationGrace: TimeInterval = 2.0
    /// How much of the child's stderr is kept (the tail is what matters).
    public static let stderrCapacity = 64 * 1024

    private let process: Process
    private let stdinWriter: FileHandle
    private let stdoutReader: FileHandle
    private let stderrReader: FileHandle
    private let stderrPump: PipePump
    private let stderrSink = BoundedSink(capacity: InteractiveProcess.stderrCapacity)
    /// type's own `NSLock`: one lock, one justification,
    private let tornDownBox = LockedState(false)
    /// Set once `run()` succeeded. `waitUntilExit()` on a Process that never
    /// launched blocks forever — the first version of this type hung the
    /// whole test bundle from `deinit` after a failed spawn.
    private let launchedBox = LockedState(false)
    #if os(Windows)
    /// Built once: on Windows every `FileHandle.fileDescriptor` allocates a
    /// fresh CRT descriptor over the same handle.
    private let stdoutWindowsReader: WindowsPipeReader?
    #endif

    /// The spawned child's pid.
    public var processIdentifier: Int32 { process.processIdentifier }
    /// Whether the child is still running.
    public var isRunning: Bool { !process.hasExited }
    /// Everything the child wrote to stderr so far (bounded), trimmed.
    public var stderrText: String { stderrSink.text() }

    /// The descriptors this process owns, for asserting their flags.
    ///
    /// Internal rather than public: no consumer needs it, and it is named for
    /// what it returns rather than for the test that reads it — a
    /// `…ForTesting` accessor would make the test the API's reason to exist.
    /// `LinuxHangRegressionTests` reads it to check `FD_CLOEXEC` on the LIVE
    /// descriptors, which is the only way to prove the product sets the flag
    /// rather than that a helper could set it.
    var pipeDescriptors: [(name: String, fd: Int32)] {
        [
            ("stdin write", stdinWriter.fileDescriptor),
            ("stdout read", stdoutReader.fileDescriptor),
            ("stderr read", stderrReader.fileDescriptor),
        ]
    }

    /// Spawn `executablePath` with pipes on all three streams.
    ///
    /// - Parameters:
    ///   - executablePath: an absolute path — resolve names with ``ExecutableResolver``.
    ///   - arguments: the child's argv after its name.
    ///   - environment: the variables, read according to `environmentMode`.
    ///   - environmentMode: `.merge` (the default) layers `environment` over the
    ///     parent's; `.replace` makes it the child's WHOLE environment, for a
    ///     child the host does not trust with its own. Under `.replace` there is
    ///     no PATH, which is why `executablePath` must be absolute — it already
    ///     must be, so nothing new is required of the caller.
    ///   - currentDirectory: working directory; nil inherits the parent's.
    /// - Throws: ``ShellError/launchFailed(args:underlying:)`` when the spawn fails.
    public init(
        executablePath: String,
        arguments: [String] = [],
        environment: [String: String] = [:],
        environmentMode: ChildEnvironmentMode = .merge,
        currentDirectory: String? = nil
    ) throws {
        let stdinPipe = Pipe()
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        #if canImport(Darwin) || canImport(Glibc) || canImport(Musl)
        let pipeEnds = [
            stdinPipe.fileHandleForWriting, stdinPipe.fileHandleForReading,
            stdoutPipe.fileHandleForWriting, stdoutPipe.fileHandleForReading,
            stderrPipe.fileHandleForWriting, stderrPipe.fileHandleForReading,
        ]
        for fd in pipeEnds {
            _ = fcntl(fd.fileDescriptor, F_SETFD, FD_CLOEXEC)
        }
        #endif

        let proc = makeChildProcess(
            ChildSpec(
                args: [executablePath] + arguments, cwd: currentDirectory, env: environment,
                envMode: environmentMode))
        proc.standardInput = stdinPipe
        proc.standardOutput = stdoutPipe
        proc.standardError = stderrPipe

        process = proc
        stdinWriter = stdinPipe.fileHandleForWriting
        stdoutReader = stdoutPipe.fileHandleForReading
        stderrReader = stderrPipe.fileHandleForReading
        #if os(Windows)
        stdoutWindowsReader = WindowsPipeReader(stdoutPipe.fileHandleForReading)
        #endif

        let sink = stderrSink
        stderrPump = PipePump(handle: stderrReader, onChunk: { sink.append($0) }, onEnd: {})
        stderrPump.start()

        do {
            try withCleanChildSignals { try proc.run() }
            launchedBox.withLock { $0 = true }
        } catch {
            stderrPump.stop(waiting: true)
            tornDownBox.withLock { $0 = true }
            throw ShellError.launchFailed(args: [executablePath] + arguments, underlying: error.localizedDescription)
        }
    }

    deinit {
        terminate()
    }

    // MARK: Writing

    /// Write `data` followed by a newline to the child's stdin.
    public func sendLine(_ data: Data) throws {
        guard !isTornDown else { throw ShellError.launchFailed(args: [], underlying: "process already terminated") }
        stdinWriter.write(data + Data("\n".utf8))
    }

    /// Write a UTF-8 string followed by a newline to the child's stdin.
    public func sendLine(_ text: String) throws {
        try sendLine(Data(text.utf8))
    }

    /// Close the child's stdin, so a child that reads to EOF knows the
    /// request is complete.
    ///
    /// A one-shot child — write a request, read an answer, exit — blocks
    /// forever on a stdin that is still open, because "no more bytes yet"
    /// and "no more bytes ever" look identical to it. Without this the
    /// caller's only exit is its own deadline, which reads as a hung plugin
    /// rather than a protocol it never completed.
    ///
    /// Idempotent, and safe after `terminate()`: closing a closed handle is
    /// not an error worth propagating to a caller that is finishing anyway.
    public func closeInput() {
        guard !isTornDown else { return }
        try? stdinWriter.close()
    }

    // MARK: Reading

    /// Read one line (without its newline) from the child's stdout.
    ///
    /// Waits until a full line arrived, the child closed stdout, or
    /// `deadline` passed — polled, never a bare blocking read, so a child
    /// that holds stdout open and never answers cannot wedge the caller.
    /// - Returns: the line, or nil on EOF or deadline.
    public func readLine(deadline: Date) -> Data? {
        #if canImport(Darwin) || canImport(Glibc) || canImport(Musl)
        return readLinePOSIX(deadline: deadline)
        #elseif os(Windows)
        return readLineWindows(deadline: deadline)
        #else
        return nil
        #endif
    }

    #if canImport(Darwin) || canImport(Glibc) || canImport(Musl)
    /// `poll` for readability, then one byte: a line reader must not consume
    /// the byte after the newline, so it cannot read in blocks.
    private func readLinePOSIX(deadline: Date) -> Data? {
        var line = Data()
        let fd = stdoutReader.fileDescriptor
        while true {
            let remaining = deadline.timeIntervalSinceNow
            if remaining <= 0 { return nil }

            var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let ms = Int32(min(remaining * 1000, 1000))
            let ready = withUnsafeMutablePointer(to: &pfd) { poll($0, 1, ms) }
            if ready < 0 { return nil }
            if ready == 0 { continue }

            var byte: UInt8 = 0
            let n = withUnsafeMutableBytes(of: &byte) { Foundation.read(fd, $0.baseAddress, 1) }
            if n <= 0 { break }
            if byte == 0x0A { break }
            line.append(byte)
        }
        return line.isEmpty ? nil : line
    }
    #endif

    #if os(Windows)
    /// STATUS: compiles by inspection, unproven on Windows (backlog afb8cd83)
    ///
    /// Same byte-at-a-time shape as the POSIX path, for the same reason. What
    /// differs is the wait: Windows cannot block on a pipe until it is
    /// readable, so a peek that finds nothing sleeps a slice instead, bounded
    /// by whatever is left of the caller's deadline.
    private func readLineWindows(deadline: Date) -> Data? {
        guard let reader = stdoutWindowsReader else { return nil }
        var line = Data()
        while true {
            let remaining = deadline.timeIntervalSinceNow
            if remaining <= 0 { return nil }

            let (byte, endOfFile) = reader.readByte()
            guard let byte else {
                if endOfFile { break }
                Thread.sleep(forTimeInterval: min(remaining, 0.005))
                continue
            }
            if byte == 0x0A { break }
            line.append(byte)
        }
        return line.isEmpty ? nil : line
    }
    #endif

    /// Same as ``readLine(deadline:)``, decoded as UTF-8.
    public func readLineString(deadline: Date) -> String? {
        readLine(deadline: deadline).flatMap { String(data: $0, encoding: .utf8) }
    }

    // MARK: Teardown

    /// Close stdin, ask the child to stop, wait ``terminationGrace``, kill it
    /// if still alive, and reap. Idempotent; safe on every exit path.
    /// - Returns: what actually happened to the child — `.alreadyExited`,
    ///   `.graceful` or `.hardTerminated`. Discardable, so existing callers keep
    ///   compiling.
    @discardableResult
    public func terminate() -> ProcessStopOutcome {
        guard tornDownBox.claimOnce({}) else { return .alreadyExited }

        stderrPump.stop(waiting: true)
        try? stdinWriter.close()
        var outcome = ProcessStopOutcome.alreadyExited
        if launchedBox.withLock({ $0 }) {
            outcome = stopProcess(process, grace: Self.terminationGrace, poll: 0.02)
            _ = process.waitForExit()
        }
        try? stdoutReader.close()
        try? stderrReader.close()
        return outcome
    }

    private var isTornDown: Bool { tornDownBox.withLock({ $0 }) }
}

// MARK: - BoundedSink

/// Thread-safe, bounded byte accumulator for a child's stderr.
///
/// Fed from `PipePump`'s synchronous `onChunk` on the pump's reader thread, so
/// it cannot be an actor without a `Task { }` per chunk — and tasks enqueued
/// from one thread have no ordering guarantee, which would interleave the
/// stderr bytes this type exists to collect in order. That is the exception the
/// means this type needs no `@unchecked Sendable` of its own: every stored
/// property is now a `let`.
private final class BoundedSink: Sendable {
    private let state = LockedState(Data())
    private let capacity: Int

    init(capacity: Int) { self.capacity = capacity }

    func append(_ chunk: Data) {
        guard !chunk.isEmpty else { return }
        let capacity = self.capacity
        state.withLock { bytes in
            guard bytes.count < capacity else { return }
            bytes.append(chunk.prefix(capacity - bytes.count))
        }
    }

    func text() -> String {
        String(data: state.withLock({ $0 }), encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }
}

#else

/// Off macOS and Linux there is no child to talk to: no `Process`, no pipes to a spawned program,
/// and a sandboxed app may not spawn one. The type EXISTS so a package that links ShellKit
/// compiles; CONSTRUCTION REFUSES, so there is no instance whose `sendLine` could silently go
/// nowhere. ``PlatformPaths`` and ``ExecutableResolver`` above are pure path logic and stay
/// available on every platform.
public final class InteractiveProcess: Sendable {

    public static let terminationGrace: TimeInterval = 2.0
    public static let stderrCapacity = 64 * 1024

    public init(
        executablePath: String,
        arguments: [String] = [],
        environment: [String: String] = [:],
        environmentMode: ChildEnvironmentMode = .merge,
        currentDirectory: String? = nil
    ) throws {
        throw ShellError.unsupportedPlatform(
            args: [executablePath] + arguments, platform: ShellPlatform.current)
    }

    /// Unreachable: `init` always throws here, so no instance exists to ask. Present because the
    /// type's shape is part of the contract a caller compiles against.
    public var processIdentifier: Int32 { -1 }

    /// Unreachable, as ``processIdentifier``.
    public var isRunning: Bool { false }

    /// Unreachable, as ``processIdentifier``.
    public var stderrText: String { "" }

    /// Unreachable, as ``processIdentifier``.
    public func sendLine(_ data: Data) throws {
        throw ShellError.unsupportedPlatform(args: [], platform: ShellPlatform.current)
    }

    /// Unreachable, as ``processIdentifier``.
    public func sendLine(_ text: String) throws {
        throw ShellError.unsupportedPlatform(args: [], platform: ShellPlatform.current)
    }

    /// Unreachable, as ``processIdentifier``.
    public func closeInput() {}

    /// Unreachable, as ``processIdentifier``.
    public func readLine(deadline: Date) -> Data? { nil }

    /// Unreachable, as ``processIdentifier``.
    public func readLineString(deadline: Date) -> String? { nil }

    /// Unreachable, as ``processIdentifier``.
    public func terminate() -> ProcessStopOutcome { .alreadyExited }
}

#endif
