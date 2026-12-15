import AppKit
import RipcordCore

@MainActor
final class Coordinator {
    private let journal: Journal
    private var current: String?
    private var worker: Task<Void, Never>?
    private var window: ReportWindow?
    private(set) var paused = false
    private(set) var launching = false
    var onChange: () -> Void = {}
    var currentJob: Ticket? { current.flatMap { journal.find($0)?.ticket } }
    private(set) var message = "Ready for a job"

    init(journal: Journal) { self.journal = journal }

    private struct Health: Encodable {
        let name = "Ripcord"
        let version = "1.1"
        let transport = "local_socket"
        let paused: Bool
        let activeJob: String?
        var launcher = "ready"
        var freshSessionAvailable = false
        var detail: String?
    }

    var needsAccess: Bool { !AXIsProcessTrusted() || !CGPreflightPostEventAccess() }

    private func health() -> Response {
        var state = Health(paused: paused, activeJob: current)
        if launching { state.launcher = "launching"; return .json(state) }
        if current != nil { state.launcher = "occupied"; return .json(state) }
        do {
            try SkyDriver().readiness()
            state.freshSessionAvailable = !paused
        } catch let issue as Failure {
            state.launcher = issue.code
            state.detail = issue.message
            if issue.code == "not_running" {
                do {
                    _ = try SkyDriver.plan(fresh: false)
                    state.freshSessionAvailable = !paused
                } catch let unavailable as Failure {
                    state.launcher = unavailable.code
                    state.detail = unavailable.message
                } catch { state.launcher = "unknown" }
            }
            if issue.code == "not_focused" {
                state.freshSessionAvailable = !paused
                state.detail = "Skydive is idle. Use --fresh to begin a new session."
            }
        }
        catch { state.launcher = "unknown" }
        return .json(state)
    }

    private func requireFreeDesktop() throws {
        guard !paused else { throw Failure(503, "paused", "Requests are paused in Ripcord.") }
        guard current == nil, !launching else {
            throw Failure(409, "busy", "The desktop is reserved. No additional request was queued.")
        }
    }

    func launchSkydive() async throws {
        try requireFreeDesktop()
        let plan = try SkyDriver.plan(fresh: false)
        launching = true
        message = "Opening Skydive…"
        onChange()
        defer { launching = false; onChange() }
        do {
            let driver = try await plan.connect()
            try await driver.showOnly()
            message = "Skydive is open"
        } catch {
            message = "Could not open Skydive"
            throw error
        }
    }

    func handle(_ request: Request) async -> Response {
        do {
            if request.method == "GET", request.path == "/v1/status" { return health() }
            if request.method == "POST", request.path == "/v1/skydive/launch" {
                guard request.body.isEmpty else { throw Failure(400, "unexpected_body", "The launch route takes no arguments.") }
                try await launchSkydive()
                return health()
            }
            if request.method == "POST", request.path == "/v1/jobs" {
                let brief = try Brief.read(request.body)
                if let existing = try journal.existing(key: request.key, brief: brief) { return .json(existing.ticket) }
                let ticket = try start(brief, key: request.key)
                return .json(ticket, status: 202)
            }
            let parts = request.path.split(separator: "/").map(String.init)
            guard (3...4).contains(parts.count), parts[0] == "v1", parts[1] == "jobs",
                  let item = journal.find(parts[2]) else { throw Failure(404, "not_found", "No matching job or route.") }
            if parts.count == 3, request.method == "GET" { return .json(item.ticket) }
            if parts.last == "report", request.method == "GET" {
                guard let body = item.report else { throw Failure(409, "no_report", "No report has been saved for this job.") }
                return .markdown(body)
            }
            if parts.last == "cancel", request.method == "POST" {
                guard item.ticket.state.terminal || current == item.ticket.id else {
                    throw Failure(409, "not_current", "That job is no longer active.")
                }
                if !item.ticket.state.terminal { try cancel() }
                return .json(journal.find(item.ticket.id)?.ticket)
            }
            throw Failure(404, "not_found", "Unknown route.")
        } catch { return .error(error) }
    }

    private func start(_ brief: Brief, key: String?) throws -> Ticket {
        try requireFreeDesktop()
        let plan = try SkyDriver.plan(fresh: brief.freshSession)
        let job = try Receipt(brief: brief, key: key)
        try journal.put(job)
        let ticket = job.ticket
        current = ticket.id
        message = "Preparing \(ticket.code)"
        onChange()
        worker = Task { [weak self] in
            await self?.run(plan: plan, brief: brief, ticket: ticket)
        }
        return ticket
    }

    private func run(plan: SkyDriver.Plan, brief: Brief, ticket: Ticket) async {
        let id = ticket.id
        var attempted = false
        do {
            let driver = try await plan.connect()
            try Task.checkCancellation()
            let prompt = brief.prompt(code: ticket.code)
            try await driver.send(prompt) { !Task.isCancelled && self.current == id }
            attempted = true
            try Task.checkCancellation()
            // Do not resubmit if the app loses focus, restarts, or fails to acknowledge.
            let acknowledgement = ContinuousClock.now.advanced(by: .seconds(9))
            while try !driver.busy() {
                guard ContinuousClock.now < acknowledgement else {
                    throw Failure(409, "no_ack", "Skydive did not confirm it started. Check the screen before retrying.")
                }
                try await Task.sleep(for: .milliseconds(150))
            }
            guard current == id, var running = journal.find(id) else { return }
            try running.ticket.transition(to: .running, "Skydive accepted the request.")
            try journal.put(running)
            message = "Running \(ticket.code)"
            onChange()
            if brief.mode == .report {
                window = ReportWindow(brief: brief, ticket: ticket) { [weak self] text in
                    guard let self else { throw Failure(409, "closed", "Ripcord has closed.") }
                    try self.save(text: text, id: id)
                } cancel: { [weak self] in
                    if self?.current == id { self?.cancelFromUI() }
                }
                window?.show()
            }
            var idleSince: Date?
            while current == id && !Task.isCancelled {
                if Date.now >= ticket.expiresAt {
                    try finish(id, .timedOut, "The wait expired. Check Skydive before starting another task.")
                    break
                }
                if try driver.busy() { idleSince = nil }
                else {
                    let since = idleSince ?? Date.now
                    idleSince = since
                    if Date.now.timeIntervalSince(since) >= 1.5 && driver.exactDraft(prompt) {
                        try finish(id, .unconfirmed, "Skydive returned the draft without confirming execution. No repeat key was sent.")
                        break
                    }
                    if brief.mode == .task && Date.now.timeIntervalSince(since) >= 1.5 {
                        try finish(id, .submitted, "Skydive accepted the task and returned to idle. The result has not been checked.")
                        break
                    }
                    if brief.mode == .report && Date.now.timeIntervalSince(since) >= 15 {
                        try finish(id, .unconfirmed, "Skydive returned to idle without saving a report. No report is available.")
                        break
                    }
                }
                try await Task.sleep(for: .milliseconds(500))
            }
        } catch {
            guard current == id, !Task.isCancelled else { return }
            let reason = (error as? Failure)?.message ?? "Could not record the job state. Check Skydive before retrying."
            do { try finish(id, attempted ? .unconfirmed : .failed, reason) }
            catch { handleJournalFailure() }
        }
    }

    private func save(text: String, id: String) throws {
        guard current == id, var item = journal.find(id) else {
            throw Failure(409, "wrong_job", "This report is no longer active.")
        }
        try item.save(text)
        try journal.put(item)
        closeTask(item.ticket)
    }

    private func finish(_ id: String, _ state: State, _ detail: String) throws {
        guard current == id, var item = journal.find(id) else { return }
        try item.ticket.transition(to: state, detail)
        try journal.put(item)
        closeTask(item.ticket)
    }

    private func closeTask(_ ticket: Ticket) {
        current = nil
        worker?.cancel()
        worker = nil
        window?.hide()
        window = nil
        message = "\(ticket.code) · \(ticket.state.rawValue.replacingOccurrences(of: "_", with: " "))"
        onChange()
    }

    private func handleJournalFailure() {
        paused = true
        message = "Could not write the job file. Requests paused."
        onChange()
    }

    func showWindow() { window?.show() }
    func togglePause() { paused.toggle(); onChange() }

    func cancel() throws {
        if let id = current {
            try finish(id, .cancelled, "Ripcord stopped waiting. If Skydive is active, stop it in Skydive.")
        }
    }

    func cancelFromUI() {
        do { try cancel() }
        catch { handleJournalFailure() }
    }
}
