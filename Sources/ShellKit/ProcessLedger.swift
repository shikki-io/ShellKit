import CoreKit
import Foundation

/// Who asked for a process: the lane, session, flow and spec that started it.
public struct ProcessOwner: Codable, Sendable, Equatable {
    public var lane: String?
    public var session: String?
    public var flowCorrelation: String?
    public var spec: String?
    public var wave: String?

    public init(
        lane: String? = nil, session: String? = nil, flowCorrelation: String? = nil,
        spec: String? = nil, wave: String? = nil
    ) {
        self.lane = lane
        self.session = session
        self.flowCorrelation = flowCorrelation
        self.spec = spec
        self.wave = wave
    }

    /// The owner of a spawn nobody named.
    public static let unknown = ProcessOwner()
}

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

    public init(
        id: String, pid: Int32, pgid: Int32, startTime: Double?, verb: String, command: [String],
        cwd: String?, owner: ProcessOwner, started: Date, deadline: Date?, intent: String?,
        ended: Date? = nil, exitStatus: Int32? = nil, endReason: ProcessEndReason? = nil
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
    }
}

/// A persistent record of every process started through ShellKit.
public protocol ProcessLedger: Sendable {
    /// Write a new open entry.
    func record(_ entry: ProcessLedgerEntry) throws
    /// Mark the entry ended, with its exit status when it had one and the reason it ended.
    func close(id: String, exitStatus: Int32?, reason: ProcessEndReason, ended: Date) throws
    /// Every readable entry, open and closed, oldest first.
    func entries() throws -> [ProcessLedgerEntry]
    /// The file names of entries that exist but cannot be decoded.
    func unreadableEntries() throws -> [String]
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
