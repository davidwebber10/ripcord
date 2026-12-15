import Foundation

public enum State: String, Codable, Sendable {
    case starting, running, completed, submitted, failed, unconfirmed, cancelled
    case timedOut = "timed_out"

    public var terminal: Bool { self != .starting && self != .running }
}

public struct Ticket: Codable, Sendable {
    public let id: String
    public let mode: Mode
    public private(set) var state: State
    public let createdAt: Date
    public let expiresAt: Date
    public private(set) var updatedAt: Date
    public private(set) var detail: String
    public var code: String { String(id.prefix(6)).uppercased() }

    public init(brief: Brief, now: Date = .now) {
        id = UUID().uuidString.lowercased()
        mode = brief.mode
        state = .starting
        detail = "Preparing the Skydive composer."
        createdAt = now
        updatedAt = now
        expiresAt = now.addingTimeInterval(TimeInterval(brief.timeoutSeconds))
    }

    public mutating func transition(to next: State, _ message: String, now: Date = .now) throws {
        guard !state.terminal, next != .starting,
              next != .completed || (mode == .report && state == .running),
              next != .submitted || (mode == .task && state == .running) else {
            throw Failure(409, "invalid_transition", "That job cannot be changed.")
        }
        state = next
        detail = message
        updatedAt = now
    }
}

public struct Receipt: Codable, Sendable {
    public var ticket: Ticket
    public let keyHash: String?
    public let requestHash: String
    public var report: String?

    public init(brief: Brief, key: String?) throws {
        ticket = Ticket(brief: brief)
        keyHash = key.map { JSON.digest(Data($0.utf8)) }
        requestHash = try brief.fingerprint
    }

    public mutating func save(_ text: String, now: Date = .now) throws {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, clean.utf8.count <= 128 * 1024 else {
            throw Failure(400, "invalid_report", "Enter a report of up to 128 KB.")
        }
        guard now < ticket.expiresAt else {
            throw Failure(409, "expired", "This job has expired.")
        }
        try ticket.transition(to: .completed, "Report saved. Review the reported observations independently.", now: now)
        report = clean + "\n"
    }
}
