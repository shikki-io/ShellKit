import CoreKit
import Foundation

/// Who asked for a process: the lane, session, flow and spec that started it.
///
/// The same five fields now live in CoreKit as ``WorkOwner``, because an
/// in-process task on iOS has an owner too and the record is shared. This is
/// an alias rather than a second struct: a duplicate here would be a second
/// vocabulary for one concept, and every existing caller keeps compiling.
public typealias ProcessOwner = WorkOwner

/// Why a ledger entry ended.
public enum ProcessEndReason: String, Codable, Sendable, Equatable {
    /// The child ran to its own end; the entry carries its exit status.
    case exited
    /// The deadline fired and the child was stopped.
    case timedOut
    /// The caller was cancelled and the child was stopped.
    case cancelled
    /// The run failed some other way.
    case failed

    /// The reason a run that threw ended for.
    public init(error: any Error) {
        switch error {
        case ShellError.timeout: self = .timedOut
        case is CancellationError: self = .cancelled
        default: self = .failed
        }
    }
}

/// One process the fleet started: what, for whom, since when, and until when it may run.
public struct ProcessLedgerEntry: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let pid: Int32
    public let pgid: Int32
    public let startTime: Double?
    public let verb: String
    public let command: [String]
    public let cwd: String?
    public let owner: ProcessOwner
    public let started: Date
    public let deadline: Date?
    public let intent: String?
    public var ended: Date?
    public var exitStatus: Int32?
    public var endReason: ProcessEndReason?
    /// What has been seen of the child while it ran: bytes, last activity,
    /// the tail of its output and how far it reports being.
    public var activity: WorkActivity

    public init(
        id: String, pid: Int32, pgid: Int32, startTime: Double?, verb: String, command: [String],
        cwd: String?, owner: ProcessOwner, started: Date, deadline: Date?, intent: String?,
        ended: Date? = nil, exitStatus: Int32? = nil, endReason: ProcessEndReason? = nil,
        activity: WorkActivity = WorkActivity()
    ) {
        self.id = id
        self.pid = pid
        self.pgid = pgid
        self.startTime = startTime
        self.verb = verb
        self.command = command
        self.cwd = cwd
        self.owner = owner
        self.started = started
        self.deadline = deadline
        self.intent = intent
        self.ended = ended
        self.exitStatus = exitStatus
        self.endReason = endReason
        self.activity = activity
    }

    /// Decoded field by field so an entry written by an older ShellKit, which
    /// had no ``activity``, still reads rather than throwing.
    ///
    /// This matters more than it looks: `FileProcessLedger.entries()` decodes
    /// with `try?`, so a synthesised initialiser would make every pre-0.17
    /// entry VANISH from the ledger instead of failing loudly — a reader would
    /// see an empty directory and conclude nothing was running.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        pid = try container.decode(Int32.self, forKey: .pid)
        pgid = try container.decode(Int32.self, forKey: .pgid)
        startTime = try container.decodeIfPresent(Double.self, forKey: .startTime)
        verb = try container.decode(String.self, forKey: .verb)
        command = try container.decode([String].self, forKey: .command)
        cwd = try container.decodeIfPresent(String.self, forKey: .cwd)
        owner = try container.decode(WorkOwner.self, forKey: .owner)
        started = try container.decode(Date.self, forKey: .started)
        deadline = try container.decodeIfPresent(Date.self, forKey: .deadline)
        intent = try container.decodeIfPresent(String.self, forKey: .intent)
        ended = try container.decodeIfPresent(Date.self, forKey: .ended)
        exitStatus = try container.decodeIfPresent(Int32.self, forKey: .exitStatus)
        endReason = try container.decodeIfPresent(ProcessEndReason.self, forKey: .endReason)
        activity = try container.decodeIfPresent(WorkActivity.self, forKey: .activity) ?? WorkActivity()
    }
}

/// A persistent record of every process started through ShellKit.
public protocol ProcessLedger: Sendable {
    /// Write a new open entry.
    func record(_ entry: ProcessLedgerEntry) throws
    /// Mark the entry ended, with its exit status when it had one and the reason it ended.
    func close(id: String, exitStatus: Int32?, reason: ProcessEndReason, ended: Date) throws
    /// Republish an entry that is already open, so another process can read
    /// fresh activity without waiting for the child to end.
    func update(_ entry: ProcessLedgerEntry) throws
    /// Every readable entry, open and closed, oldest first.
    func entries() throws -> [ProcessLedgerEntry]
    /// The file names of entries that exist but cannot be decoded.
    func unreadableEntries() throws -> [String]
}

extension ProcessLedger {
    /// Default: republishing is an atomic rewrite, which is what ``record``
    /// already is. A conformer that distinguishes the two may override it.
    public func update(_ entry: ProcessLedgerEntry) throws { try record(entry) }
}

/// A ``ProcessLedger`` that keeps one JSON file per entry in a directory the caller supplies.
public struct FileProcessLedger: ProcessLedger {
    private let directory: URL
    private let codec = JSONCodec()

    public init(directory: URL) {
        self.directory = directory
    }

    public func record(_ entry: ProcessLedgerEntry) throws {
        try write(entry)
    }

    public func close(id: String, exitStatus: Int32?, reason: ProcessEndReason, ended: Date) throws {
        let file = file(for: id)
        guard var entry = try? codec.decode(ProcessLedgerEntry.self, from: Data(contentsOf: file)) else { return }
        entry.ended = ended
        entry.exitStatus = exitStatus
        entry.endReason = reason
        try write(entry)
    }

    public func entries() throws -> [ProcessLedgerEntry] {
        try entryFiles()
            .compactMap { try? codec.decode(ProcessLedgerEntry.self, from: Data(contentsOf: $0)) }
            .sorted { $0.started < $1.started }
    }

    public func unreadableEntries() throws -> [String] {
        try entryFiles()
            .filter { (try? codec.decode(ProcessLedgerEntry.self, from: Data(contentsOf: $0))) == nil }
            .map(\.lastPathComponent)
    }

    private func entryFiles() throws -> [URL] {
        guard FileManager.default.fileExists(atPath: directory.path) else { return [] }
        return try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == Self.fileExtension }
    }

    private func file(for id: String) -> URL {
        directory.appending(path: id).appendingPathExtension(Self.fileExtension)
    }

    private static let fileExtension = "json"

    private func write(_ entry: ProcessLedgerEntry) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try codec.encode(entry).write(to: file(for: entry.id), options: .atomic)
    }
}
