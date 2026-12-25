import CoreKit
import Foundation

// MARK: - A process entry, as tracked work

extension ProcessLedgerEntry {
    /// This entry as the platform-neutral record a CoreKit-shaped reader
    /// consumes.
    ///
    /// The pid, the process group and the start time do not survive the
    /// projection, and that is correct: they are how a SUBPROCESS is
    /// identified, and an in-process task on iOS has none of them. What
    /// crosses is what every follower needs — who asked, since when, until
    /// when, what has been seen, and how it ended.
    ///
    /// ``WorkRequirement/shell`` is always present, because an entry in this
    /// ledger is by definition an external program. That is what keeps such
    /// work off a node with no shell.
    public var trackedWork: TrackedWork {
        TrackedWork(
            id: id,
            kind: verb.isEmpty ? "process" : verb,
            detail: intent ?? command.joined(separator: " "),
            owner: owner,
            requirements: [.shell],
            started: started,
            deadline: deadline,
            activity: activity,
            ended: ended,
            endStatus: exitStatus,
            endReason: endReason?.workEndReason
        )
    }
}

extension ProcessEndReason {
    /// The neutral reason this one corresponds to.
    ///
    /// `exited` and `ended` are the same event under two names: this package
    /// said "the child exited", the contract says "the work ended", and the
    /// raw values cannot simply be unified because entries already on disk
    /// carry the old spelling.
    public var workEndReason: WorkEndReason {
        switch self {
        case .exited: .ended
        case .timedOut: .timedOut
        case .cancelled: .cancelled
        case .failed: .failed
        }
    }
}

// MARK: - Liveness for a pid-backed entry

/// Whether the process an entry recorded can still run.
public enum ProcessEntryLiveness {
    /// True gone, false alive, nil when it could not be determined.
    ///
    /// Three questions in order, and the order is the design:
    ///
    /// 1. A closed entry is gone; nothing more will come of it.
    /// 2. ``ProcessLiveness/isGone(_:)`` answers for the pid — including the
    ///    zombie case the cheap probe misses.
    /// 3. A LIVE pid is still only the right process if its start time
    ///    matches. Pids are recycled, and a recycled pid running somebody
    ///    else's program means the recorded work is gone, not running. An
    ///    entry with no recorded start time cannot be checked that way, so the
    ///    answer is nil rather than a guess — which leaves a lock held, the
    ///    safe direction.
    public static func isGone(_ entry: ProcessLedgerEntry) -> Bool? {
        if entry.ended != nil { return true }
        switch ProcessLiveness.isGone(entry.pid) {
        case true: return true
        case nil: return nil
        case false: break
        }
        guard let recorded = entry.startTime,
            let current = ProcessIdentity.startTime(of: entry.pid)
        else { return nil }
        return abs(current - recorded) < ProcessIdentity.startTimeTolerance ? false : true
    }
}

/// A ``WorkLivenessProbe`` that answers from a ``ProcessLedger``.
///
/// The contract's probe is handed a ``TrackedWork``, which carries no pid —
/// deliberately, since in-process work has none. So the pid is recovered the
/// only honest way: by looking the entry up in the ledger that recorded it. An
/// id the ledger does not know yields nil, never "gone", because a reader that
/// cannot find a record has learned nothing about the process.
public struct ProcessLedgerLiveness: WorkLivenessProbe {
    private let ledger: any ProcessLedger

    public init(ledger: any ProcessLedger) {
        self.ledger = ledger
    }

    public func isGone(_ work: TrackedWork) -> Bool? {
        guard let entries = try? ledger.entries(),
            let entry = entries.first(where: { $0.id == work.id })
        else { return nil }
        return ProcessEntryLiveness.isGone(entry)
    }
}
