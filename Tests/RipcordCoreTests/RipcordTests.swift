import Foundation
import Testing
@testable import RipcordCore

private func bytes(_ s: String) -> Data { Data(s.utf8) }
private func brief(_ body: String = #"{"instructions":"Only in this local brief"}"#) throws -> Brief {
    try Brief.read(bytes(body))
}

@Test func receiveUnicodeOneByteAtATime() throws {
    let text = #"{"instructions":"Check café 🍁"}"#
    let data = bytes("POST /v1/jobs HTTP/1.1\r\nIdempotency-Key: order-5\r\nContent-Type: application/json; charset=utf-8\r\nContent-Length: \(text.utf8.count)\r\n\r\n\(text)")
    for index in data.indices {
        #expect(try Request.parse(Data(data.prefix(index))) == nil)
    }
    let request = try #require(try Request.parse(data))
    #expect(request.key == "order-5")
    #expect(request.method == "POST")
    #expect(request.path == "/v1/jobs")
    #expect(try Brief.read(request.body).instructions == "Check café 🍁")
}

@Test(arguments: [
    "GET /v1/status HTTP/1.1\r\nOrigin: https://example.com",
    "POST /v1/jobs HTTP/1.1\r\nContent-Length: 4\r\nContent-Length: 3",
    "POST /v1/jobs HTTP/1.1\r\nContent-Length: 600000",
    "POST /v1/jobs HTTP/1.1\r\nContent-Length: -5",
    "POST /v1/jobs HTTP/1.1\r\nTransfer-Encoding: chunked",
    "POST /v1/jobs HTTP/1.1\r\nIdempotency-Key: bad key",
    "GET /v1/jobs//cancel HTTP/1.1",
    "POST /v1/jobs HTTP/1.1\r\nContent-Type: text/plain\r\nContent-Length: 3",
    "POST /v1/jobs HTTP/1.1\r\nUpgrade: websocket",
    "GET /v1/status HTTP/1.1\r\nContent-Length: 11",
    "GET /v1/status?more=1 HTTP/1.1",
    "GET /v1/status HTTP/1.1\r\nSec-Fetch-Site: same-site"
])
func rejectInvalidHTTP(_ head: String) {
    #expect(throws: Failure.self) { try Request.parse(bytes(head + "\r\n\r\n")) }
}

@Test func rejectBodySmuggling() {
    #expect(throws: Failure.self) {
        try Request.parse(bytes("GET /v1/status HTTP/1.1\r\n\r\nGET /v1/status HTTP/1.1\r\n\r\n"))
    }
    #expect(throws: Failure.self) { try Request.parse(Data(repeating: 10, count: 8193)) }
}

@Test(arguments: [
    #"{}"#, #"{"instructions":" \n\t"}"#, #"{"instructions":"A","mode":"remote"}"#,
    #"{"instructions":"A","callback":"https://example.com"}"#,
    #"{"instructions":"A","mode":"task","report_format":"ignored"}"#,
    #"{"instructions":"A","title":"a\nb"}"#,
    #"{"instructions":"A","timeout_seconds":29}"#,
    #"{"instructions":"A","timeout_seconds":3601}"#,
    #"{"instructions":"A","timeout_seconds":true}"#,
    #"{"instructions":"A","fresh_session":"yes"}"#,
    #"{"instructions":"A","report_format":" "}"#, #"{"instructions":"A\u0007"}"#
])
func rejectBadJobs(_ body: String) {
    #expect(throws: Failure.self) { try brief(body) }
}

@Test func jobsSeparateInstructionsFromReportPrompt() throws {
    let review = try brief()
    let task = try brief(#"{"mode":"task","instructions":"Check Calculator."}"#)
    let fresh = try brief(#"{"fresh_session":true,"instructions":"Only in this local brief"}"#)
    #expect(!review.freshSession)
    #expect(fresh.freshSession)
    #expect(try fresh.fingerprint != review.fingerprint)
    #expect(!review.prompt(code: "ABC").contains(review.instructions))
    #expect(review.prompt(code: "ABC").contains("QA Report ABC"))
    #expect(task.prompt(code: "XYZ").contains("Check Calculator."))
}

@Test func reportSavedExactlyOnce() throws {
    var receipt = try Receipt(brief: brief(), key: "demo")
    #expect(throws: Failure.self) { try receipt.save("Preflight is not evidence") }
    try receipt.ticket.transition(to: .running, "Sent")
    #expect(throws: Failure.self) { try receipt.save(" \n") }
    #expect(throws: Failure.self) { try receipt.save(String(repeating: "x", count: 131073)) }
    #expect(throws: Failure.self) { try receipt.save("Late", now: receipt.ticket.expiresAt) }
    try receipt.save(" ## Results\n- Observed 12.5 \n ")
    #expect(receipt.report == "## Results\n- Observed 12.5\n")
    #expect(receipt.ticket.state == .completed)
    #expect(throws: Failure.self) { try receipt.save("overwrite") }
    #expect(throws: Failure.self) { try receipt.ticket.transition(to: .cancelled, "Late cancel") }
}

@Test func taskCannotBecomeVerifiedReport() throws {
    var receipt = try Receipt(brief: brief(#"{"instructions":"Calculate","mode":"task"}"#), key: nil)
    try receipt.ticket.transition(to: .running, "Accepted")
    #expect(throws: Failure.self) { try receipt.save("Imaginary result") }
    try receipt.ticket.transition(to: .submitted, "Idle")
    #expect(receipt.report == nil)
}

private func folder() -> URL {
    FileManager.default.temporaryDirectory.appendingPathComponent("rpc-" + UUID().uuidString.prefix(8))
}

@Test func restartDoesNotReplayOrExposeBrief() throws {
    let url = folder()
    defer { try? FileManager.default.removeItem(at: url) }
    let job = try brief()
    let journal = try Journal(root: url)
    var interrupted = try Receipt(brief: job, key: "lost-reply")
    try interrupted.ticket.transition(to: .running, "Working")
    try journal.put(interrupted)
    var saved = try Receipt(brief: job, key: "saved")
    try saved.ticket.transition(to: .running, "Running")
    try saved.save("Actual result")
    try journal.put(saved)
    let reopened = try Journal(root: url)
    let jobText = try String(contentsOf: url.appendingPathComponent("jobs/\(interrupted.ticket.id).json"), encoding: .utf8)
    #expect(!jobText.contains(job.instructions))
    #expect(!jobText.contains("lost-reply"))
    #expect(try reopened.existing(key: "lost-reply", brief: job)?.ticket.state == .unconfirmed)
    #expect(try reopened.existing(key: "saved", brief: job)?.ticket.id == saved.ticket.id)
    #expect(reopened.find(saved.ticket.id)?.report == "Actual result\n")
    #expect(throws: Failure.self) { try reopened.existing(key: "saved", brief: brief(#"{"instructions":"Different"}"#)) }
}

@Test func oneServerAndPrivateFolder() throws {
    let url = folder()
    defer { try? FileManager.default.removeItem(at: url) }
    let first = try LocalServer(root: url)
    try first.start { _ in .json(["ok": true]) }
    try withExtendedLifetime(first) {
        #expect(throws: Failure.self) { try LocalServer(root: url) }
        let mode = try FileManager.default.attributesOfItem(atPath: first.path)[.posixPermissions] as? Int
        #expect(mode == 0o600)
    }
}

@Test func refusesUnsafePaths() throws {
    let folderURL = folder()
    let alias = folder()
    defer {
        try? FileManager.default.removeItem(at: alias)
        try? FileManager.default.removeItem(at: folderURL)
    }
    try Journal.privateDirectory(folderURL)
    try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: folderURL)
    #expect(throws: Failure.self) { try Journal(root: alias) }
    let path = folderURL.appendingPathComponent("api.sock")
    try bytes("unrelated file").write(to: path)
    let server = try LocalServer(root: folderURL)
    #expect(throws: Failure.self) { try server.start { _ in .markdown("should not start") } }
    #expect(try Data(contentsOf: path) == bytes("unrelated file"))
}

@Test func coldStartupIsAlreadyFresh() throws {
    #expect(try LaunchAction.resolve(instances: 0, fresh: false, textMode: true) == .open)
    #expect(try LaunchAction.resolve(instances: 0, fresh: true, textMode: true) == .open)
}

@Test func launchPreservesExistingSessionByDefault() throws {
    #expect(try LaunchAction.resolve(instances: 1, fresh: false, textMode: true) == .reuse)
    #expect(try LaunchAction.resolve(instances: 1, fresh: true, textMode: true) == .restart)
}

@Test func unsafeStartsAreBlocked() {
    #expect(throws: Failure.self) { try LaunchAction.resolve(instances: 2, fresh: false, textMode: true) }
    #expect(throws: Failure.self) { try LaunchAction.resolve(instances: 0, fresh: true, textMode: false) }
    #expect(throws: Failure.self) { try LaunchAction.resolve(instances: 1, fresh: true, textMode: false) }
}
