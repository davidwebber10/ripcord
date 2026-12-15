import Foundation
import Darwin

/// Single-writer journal. The API never accepts a filesystem path.
public final class Journal {
    public let root: URL
    private let jobs: URL
    private var receipts = [String: Receipt]()
    private var keys = [String: String]()

    public static func privateDirectory(_ url: URL) throws {
        if mkdir(url.path, 0o700) != 0 && errno != EEXIST {
            throw Failure(500, "directory", "Cannot create the private Ripcord folder.")
        }
        var info = stat()
        guard lstat(url.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFDIR,
              info.st_uid == getuid(), info.st_mode & 0o077 == 0 else {
            throw Failure(500, "unsafe_folder", "Use an owner-only directory with no symlinks.")
        }
    }

    public init(root: URL, now: Date = .now) throws {
        self.root = root
        jobs = root.appendingPathComponent("jobs", isDirectory: true)
        try Self.privateDirectory(root)
        try Self.privateDirectory(jobs)
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        decoder.dateDecodingStrategy = .iso8601
        for url in try FileManager.default.contentsOfDirectory(at: jobs, includingPropertiesForKeys: nil) where url.pathExtension == "json" {
            let name = url.deletingPathExtension().lastPathComponent
            guard UUID(uuidString: name) != nil else { continue }
            var s = stat()
            guard lstat(url.path, &s) == 0, s.st_mode & S_IFMT == S_IFREG,
                  s.st_uid == getuid(), s.st_size <= 1024 * 1024 else {
                throw Failure(500, "invalid_journal", "A saved job is not a safe local file.")
            }
            var item = try decoder.decode(Receipt.self, from: Data(contentsOf: url))
            guard item.ticket.id == name else { throw Failure(500, "invalid_journal", "A saved job has a mismatched ID.") }
            if !item.ticket.state.terminal {
                try item.ticket.transition(to: .unconfirmed, "Ripcord restarted before confirming the result. Check Skydive before retrying.", now: now)
                try put(item)
            } else {
                index(item)
            }
        }
    }

    private func index(_ item: Receipt) {
        receipts[item.ticket.id] = item
        if let hash = item.keyHash { keys[hash] = item.ticket.id }
    }

    public func existing(key: String?, brief: Brief) throws -> Receipt? {
        guard let key, let id = keys[JSON.digest(Data(key.utf8))], let receipt = receipts[id] else { return nil }
        guard try brief.fingerprint == receipt.requestHash else {
            throw Failure(409, "key_reused", "This idempotency key already belongs to another request.")
        }
        return receipt
    }

    public func put(_ receipt: Receipt) throws {
        let file = jobs.appendingPathComponent(receipt.ticket.id + ".json")
        try JSON.encode(receipt).write(to: file, options: .atomic)
        index(receipt)
    }

    public func find(_ id: String) -> Receipt? { receipts[id] }
}
