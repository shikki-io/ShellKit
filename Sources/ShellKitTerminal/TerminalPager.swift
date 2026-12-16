//
//  TerminalPager.swift
//  ShellKitTerminal
//

import CoreKit
import Foundation
import ShellKit

// MARK: - PagerDecision

/// Whether output goes through a pager, and when it does not, why.
///
/// A decision rather than a `Bool`, because "we did not page" has four
/// different causes and the one that applies is what a `--debug` run, and a
/// test, need to see.
public enum PagerDecision: Sendable, Equatable {
    /// Spawn `command` and write the content to its stdin.
    case page(command: [String])
    /// The result stream is a pipe or a file. Paging it would hand a pager a
    /// terminal it does not own and corrupt the stream.
    case notATerminal
    /// The operator passed `--no-pager`.
    case suppressed
    /// The content already fits on screen.
    case fits
    /// No pager is configured and none of the fallbacks exist on this machine.
    case noPagerAvailable
}

// MARK: - TerminalPager

/// Sends long output through the operator's pager, and decides when not to.
///
/// ## Why the decision is separate from the spawn
///
/// ``decide(contentLines:terminal:noPager:environment:)`` is pure and total:
/// it reads nothing, spawns nothing, and returns the reason for its answer, so
/// every rule below is pinned by a test with a literal device. ``run(_:_:)``
/// is the only part that touches a process, and it is deliberately thin.
///
/// ## The rules
///
/// Paging happens only when ALL of these hold — the first that fails is the
/// returned reason:
///
/// 1. The result stream is a terminal. Piping into `less` is how a pager ends
///    up writing escape sequences into a log file.
/// 2. `--no-pager` was not given.
/// 3. The content is taller than the terminal. A 5-line list does not deserve
///    a full-screen program.
/// 4. A pager exists: `PAGER`, else `less`, else `more`.
///
/// `less` is given `-F -R -X`: quit if it fits anyway, pass colour through,
/// and do not clear the screen on exit — so a short answer stays visible after
/// the pager quits, which is the behaviour an operator expects of a CLI and
/// not of a file viewer.
public enum TerminalPager {

    /// The pager used when `PAGER` is unset, in order of preference.
    public static let fallbacks: [[String]] = [["less", "-F", "-R", "-X"], ["more"]]

    // MARK: - Deciding

    /// Whether `contentLines` of output should be paged on this device.
    ///
    /// - Parameters:
    ///   - contentLines: how many lines the renderer produced.
    ///   - terminal: the device, from ``TerminalInfo/detect()`` at the edge.
    ///   - noPager: the `--no-pager` flag.
    ///   - environment: supplies `PAGER`.
    ///   - exists: whether a command name can be run here. Defaults to a `PATH`
    ///     lookup; a test passes its own answer so the verdict does not depend
    ///     on what happens to be installed.
    public static func decide(
        contentLines: Int,
        terminal: TerminalInfo,
        noPager: Bool = false,
        environment: TypedEnvironment = .current(),
        exists: (String) -> Bool = isExecutable
    ) -> PagerDecision {
        guard terminal.isTTY else { return .notATerminal }
        guard !noPager else { return .suppressed }
        guard contentLines > terminal.height else { return .fits }

        if let configured = environment[TerminalEnvKey.PAGER] {
            let argv = configured.split(separator: " ").map(String.init)
            guard let name = argv.first else { return .noPagerAvailable }
            return exists(name) ? .page(command: argv) : .noPagerAvailable
        }

        for candidate in fallbacks where exists(candidate[0]) {
            return .page(command: candidate)
        }
        return .noPagerAvailable
    }

    /// Whether `name` names something runnable here.
    ///
    /// The kit's own ``ExecutableResolver`` answers this — the same `PATH`
    /// walk, `PATHEXT` handling and absolute-path rule every other spawn in
    /// ShellKit goes through — so a pager is found exactly the way the child
    /// that runs it will be found.
    public static func isExecutable(_ name: String) -> Bool {
        ExecutableResolver.resolve(name) != nil
    }

    // MARK: - Running

    /// Spawn `command` and feed it `lines`.
    ///
    /// The child is attached to the caller's terminal for output and keyboard
    /// — it is the operator who scrolls it — while its stdin is a pipe this
    /// function writes and then closes. The close is what tells the pager the
    /// document ended; without it `less` waits forever on a document that is
    /// already complete.
    ///
    /// The write happens on a detached task because a pager stops reading once
    /// its buffer is full and does not resume until the operator scrolls: a
    /// synchronous write of a long list would deadlock against a child that is
    /// waiting for a keypress. This is the same pipe-deadlock the kit's
    /// executors exist to avoid, arriving from the other direction.
    ///
    /// The READ end is closed in this process as soon as the child is spawned,
    /// which is the half that is easy to forget: the child holds its own copy,
    /// so the only effect here is that the pipe now has exactly one reader. An
    /// operator who quits `less` on page one then closes the last reader, the
    /// blocked write fails with `EPIPE`, and the writer task ends. Left open,
    /// that task would block on a full pipe with nobody draining it and leak
    /// for the life of the process.
    ///
    /// - Parameters:
    ///   - output: where the pager's own output goes. Defaults to this
    ///     process's standard output — the operator's screen. A caller
    ///     verifying this path passes a file handle instead.
    /// - Returns: the pager's exit result.
    /// - Throws: whatever ``TerminalProcess/run(_:cwd:env:deadline:attachment:forwardedSignals:stop:onSpawn:)``
    ///   throws — a launch failure, or `CancellationError`.
    @discardableResult
    public static func run(
        _ command: [String],
        lines: [String],
        output: FileHandle = .standardOutput,
        errorOutput: FileHandle = .standardError
    ) async throws -> TerminalRunResult {
        let pipe = Pipe()
        let payload = Data((lines.joined(separator: "\n") + "\n").utf8)

        let writer = Task.detached(priority: .utility) {
            defer { try? pipe.fileHandleForWriting.close() }
            try? pipe.fileHandleForWriting.write(contentsOf: payload)
        }
        defer { writer.cancel() }

        return try await TerminalProcess.run(
            command,
            attachment: .handles(
                stdin: pipe.fileHandleForReading,
                stdout: output,
                stderr: errorOutput
            ),
            onSpawn: { _ in
                try? pipe.fileHandleForReading.close()
            }
        )
    }

    /// Decide, then either page `lines` or hand them back to be printed.
    ///
    /// - Returns: `nil` when the content was paged, the lines when the caller
    ///   should print them itself. A caller writes
    ///   `if let lines = try await TerminalPager.pageOrReturn(...) { print(...) }`
    ///   and never has to repeat the four rules.
    public static func pageOrReturn(
        _ lines: [String],
        terminal: TerminalInfo,
        noPager: Bool = false,
        environment: TypedEnvironment = .current()
    ) async throws -> [String]? {
        let decision = decide(
            contentLines: lines.count,
            terminal: terminal,
            noPager: noPager,
            environment: environment
        )
        guard case .page(let command) = decision else { return lines }
        try await run(command, lines: lines)
        return nil
    }
}
