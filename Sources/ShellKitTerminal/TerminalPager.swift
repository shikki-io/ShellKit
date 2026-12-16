
import CoreKit
import Foundation
import ShellKit

// MARK: - PagerDecision

/// Whether output goes through a pager and, when it does not, why: four causes a `--debug` run and a test need to see.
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

/// Sends long output through the operator's pager, and decides when not to; the decision is pure and ``run(_:_:)`` is thin.
/// It pages only on a terminal, without `--no-pager`, for content taller than it, when a pager exists; `less` gets `-F -R -X`.
public enum TerminalPager {

    /// The pager used when `PAGER` is unset, in order of preference.
    public static let fallbacks: [[String]] = [["less", "-F", "-R", "-X"], ["more"]]

    // MARK: - Deciding

    /// Whether `contentLines` of output should be paged on this device; `exists` is injectable so a test ignores installed pagers.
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

    /// Whether `name` names something runnable here, answered by ``ExecutableResolver`` as every other spawn in ShellKit is.
    public static func isExecutable(_ name: String) -> Bool {
        ExecutableResolver.resolve(name) != nil
    }

    // MARK: - Running

    /// Spawn `command` and feed it `lines` on a pipe that is closed afterwards, so the pager knows the document ended.
    /// The write is detached and the read end closed here, so quitting the pager neither deadlocks nor leaks the writer task.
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

    /// Decide, then either page `lines` and return `nil`, or hand them back for the caller to print.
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
