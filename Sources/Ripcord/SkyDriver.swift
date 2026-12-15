import AppKit
import ApplicationServices
import Security
import RipcordCore

/// The only code that interacts with Skydive. Never type to the desktop or use the clipboard.
@MainActor
struct SkyDriver {
    static let bundleID = "com.openai.sky.dive"
    private let owner: NSRunningApplication
    private let app: AXUIElement

    private static var locations: [URL] {
        [
            FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex/skydive/Skydive.app"),
            URL(filePath: "/Applications/ChatGPT.app/Contents/Resources/Skydive.app"),
            URL(filePath: "/Applications/Codex.app/Contents/Resources/Skydive.app")
        ]
    }

    private static func checkAccess() throws {
        guard AXIsProcessTrusted(), CGPreflightPostEventAccess() else {
            throw Failure(503, "accessibility_required", "macOS has not granted this process Accessibility access.")
        }
    }

    private static var textMode: Bool {
        let domain = bundleID as CFString
        return CFPreferencesCopyAppValue("skydive.launcherInput" as CFString, domain) as? String == "text"
            && CFPreferencesCopyAppValue("skydive.opensWithVoice" as CFString, domain) as? Bool != true
    }

    private static func verify(_ url: URL) throws {
        // A job may never supply a path or arguments. Verify the OpenAI binary before opening it.
        let rule = "anchor apple generic and identifier \"com.openai.sky.dive\" and certificate leaf[subject.OU] = \"2DC432GLL2\""
        var code: SecStaticCode?
        var requirement: SecRequirement?
        let flags = SecCSFlags(rawValue: 0)
        guard locations.contains(where: { $0.resolvingSymlinksInPath().path == url.resolvingSymlinksInPath().path }),
              SecStaticCodeCreateWithPath(url as CFURL, flags, &code) == errSecSuccess, let code,
              SecRequirementCreateWithString(rule as CFString, flags, &requirement) == errSecSuccess,
              let requirement, SecStaticCodeCheckValidity(code, flags, requirement) == errSecSuccess else {
            throw Failure(503, "unknown_app", "Could not verify the installed Skydive app. No launch attempted.")
        }
    }

    enum Plan {
        case open(URL)
        case reuse(SkyDriver)
        case restart(SkyDriver)

        @MainActor func connect() async throws -> SkyDriver {
            try Task.checkCancellation()
            switch self {
            case .open(let url): return try await SkyDriver.openIfNeeded(url)
            case .reuse(let driver): return driver
            case .restart(let driver): return try await driver.freshSession()
            }
        }
    }

    static func plan(fresh: Bool) throws -> Plan {
        try checkAccess()
        let count = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).count
        let action = try LaunchAction.resolve(instances: count, fresh: fresh, textMode: textMode)
        if action == .open {
            guard let url = locations.first(where: { FileManager.default.fileExists(atPath: $0.path) }) else {
                throw Failure(503, "launcher_missing", "Install and configure Skydive in text mode first.")
            }
            try verify(url)
            return .open(url)
        }
        let driver = try SkyDriver()
        do { try driver.readiness() }
        catch let issue as Failure where issue.code == "no_editor" || issue.code == "not_focused" {
            // Preparation may reveal an empty, hidden composer. It never erases a draft.
        }
        return action == .restart ? .restart(driver) : .reuse(driver)
    }

    init() throws {
        try Self.checkAccess()
        let candidates = NSRunningApplication.runningApplications(withBundleIdentifier: Self.bundleID)
        if candidates.isEmpty { throw Failure(503, "not_running", "Skydive is closed. Use ripcord launch or submit a job.") }
        guard candidates.count == 1, let owner = candidates.first, !owner.isTerminated, let url = owner.bundleURL else {
            throw Failure(409, "multiple_instances", "Expected a single running Skydive instance.")
        }
        guard Self.locations.contains(where: { $0.resolvingSymlinksInPath().path == url.resolvingSymlinksInPath().path }) else {
            throw Failure(503, "unknown_app", "Skydive is not in a recognized installation location.")
        }
        self.owner = owner
        app = AXUIElementCreateApplication(owner.processIdentifier)
        AXUIElementSetMessagingTimeout(app, 0.65)
    }

    private static func openIfNeeded(_ url: URL) async throws -> SkyDriver {
        if NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty {
            try verify(url)
            guard textMode else { throw Failure(409, "text_mode_required", "Skydive must open in text mode.") }
            do { _ = try await NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration()) }
            catch { throw Failure(503, "launch_failed", "macOS could not launch Skydive.") }
        }
        // Wait for a real editor, not just an entry in the process list.
        let deadline = ContinuousClock.now.advanced(by: .seconds(10))
        while ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(150))
            do {
                let driver = try SkyDriver()
                try driver.readiness()
                return driver
            } catch let issue as Failure where ["not_running", "unknown_state", "no_editor", "not_focused"].contains(issue.code) {
                continue
            }
        }
        throw Failure(503, "launch_incomplete", "Skydive did not expose an idle, focused text field in time.")
    }

    func showOnly() async throws {
        try await showComposer()
        _ = try inspect()
    }

    private func value(_ element: AXUIElement, _ key: String) -> CFTypeRef? {
        var result: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, key as CFString, &result) == .success else { return nil }
        return result
    }

    private func element(_ parent: AXUIElement, _ key: String) -> AXUIElement? {
        guard let object = value(parent, key), CFGetTypeID(object) == AXUIElementGetTypeID() else { return nil }
        return (object as! AXUIElement)
    }

    private func search(_ parent: AXUIElement, role: String, depth: Int = 0) -> [AXUIElement] {
        guard depth < 9 else { return [] }
        if value(parent, "AXRole") as? String == role { return [parent] }
        let children = value(parent, "AXChildren") as? [AXUIElement] ?? []
        return children.flatMap { search($0, role: role, depth: depth + 1) }
    }

    private func menu(_ name: String) -> AXUIElement? {
        guard let bar = element(app, "AXMenuBar") else { return nil }
        let session = (value(bar, "AXChildren") as? [AXUIElement])?.first { value($0, "AXTitle") as? String == "Session" }
        guard let session else { return nil }
        return search(session, role: "AXMenuItem").first { value($0, "AXTitle") as? String == name }
    }

    private func validateInstance() throws {
        guard !owner.isTerminated, owner.bundleIdentifier == Self.bundleID,
              NSRunningApplication(processIdentifier: owner.processIdentifier) == owner else {
            throw Failure(409, "launcher_changed", "Skydive changed while preparing this job.")
        }
    }

    func busy() throws -> Bool {
        try validateInstance()
        guard let stop = menu("Stop Skydive"), let enabled = value(stop, "AXEnabled") as? Bool else {
            throw Failure(503, "unknown_state", "Cannot verify Skydive’s Session menu. No input sent.")
        }
        return enabled
    }

    private func matches(_ field: AXUIElement) -> Bool {
        var pid: pid_t = 0
        return AXUIElementGetPid(field, &pid) == .success && pid == owner.processIdentifier
            && value(field, "AXRole") as? String == "AXTextArea"
            && value(field, "AXDescription") as? String == "Instructions"
            && element(field, "AXWindow").map { value($0, "AXTitle") as? String == "Skydive Launcher" } == true
    }

    private func focused() -> AXUIElement? {
        guard let f = element(app, "AXFocusedUIElement"), matches(f),
              value(f, "AXFocused") as? Bool == true else { return nil }
        return f
    }

    private func candidates() -> [AXUIElement] {
        let windows = (value(app, "AXWindows") as? [AXUIElement] ?? []).filter {
            value($0, "AXTitle") as? String == "Skydive Launcher"
        }
        let fields = windows.flatMap { search($0, role: "AXTextArea") }.filter(matches)
        if fields.isEmpty, let field = focused() { return [field] }
        return fields
    }

    private func draft(_ field: AXUIElement) -> String? { value(field, "AXValue") as? String }

    private func inspect() throws -> AXUIElement {
        guard try !busy() else { throw Failure(409, "skydive_busy", "Skydive is already working. No job was queued.") }
        let fields = candidates()
        guard fields.count == 1, let field = fields.first, let text = draft(field) else {
            throw Failure(409, "no_editor", "Show the text composer in Skydive. No job was submitted.")
        }
        guard text.isEmpty else { throw Failure(409, "draft_present", "A Skydive draft is already present. It was left intact.") }
        return field
    }

    func readiness() throws {
        let field = try inspect()
        guard let active = focused(), CFEqual(active, field) else {
            throw Failure(409, "not_focused", "Skydive’s composer lacks native focus.")
        }
    }

    // Skydive has a collapsed state that accepts AXValue without accepting input.
    // Let the app activate its editor via its own menu. Never synthesize a global shortcut.
    private func showComposer() async throws {
        guard try !busy() else { throw Failure(409, "skydive_busy", "Skydive is busy.") }
        if let show = menu("Show Composer"), candidates().isEmpty {
            guard AXUIElementPerformAction(show, kAXPressAction as CFString) == .success else {
                throw Failure(409, "hidden", "Show the Skydive composer in text mode.")
            }
            try await Task.sleep(for: .milliseconds(400))
            for _ in 0..<15 where candidates().isEmpty {
                try await Task.sleep(for: .milliseconds(100))
            }
        }
    }

    private func prepare() async throws -> AXUIElement {
        try await showComposer()
        _ = try inspect()
        if focused() == nil, let hide = menu("Hide Composer") {
            _ = try inspect()
            guard AXUIElementPerformAction(hide, kAXPressAction as CFString) == .success else {
                throw Failure(409, "not_focused", "Skydive did not activate its editor.")
            }
            for _ in 0..<20 {
                try await Task.sleep(for: .milliseconds(100))
                if menu("Show Composer") != nil, candidates().isEmpty { break }
            }
            try await showComposer()
        }
        try readiness()
        guard let active = focused() else {
            throw Failure(409, "editor_changed", "Focus changed. No job was submitted.")
        }
        return active
    }

    /// Opt-in per request. Never close an unreadable, occupied, or busy composer.
    /// Launch normally, without changing any preference or passing private arguments.
    private func freshSession() async throws -> SkyDriver {
        guard let url = owner.bundleURL else { throw Failure(503, "unknown_app", "Missing Skydive bundle.") }
        try Self.verify(url)
        try await showComposer()
        _ = try inspect()
        try await Task.sleep(for: .milliseconds(160))
        try Task.checkCancellation()
        guard Self.textMode, try draft(inspect()) == "", owner.terminate() else {
            throw Failure(409, "relaunch_refused", "Could not safely reopen Skydive.")
        }
        // Once quit has been requested, always attempt to restore the app even on cancellation.
        let reopen = Task { @MainActor in
            for _ in 0..<50 {
                if owner.isTerminated { break }
                try await Task.sleep(for: .milliseconds(100))
            }
            guard owner.isTerminated else { throw Failure(409, "quit_timeout", "Skydive did not quit. Nothing was forced.") }
            return try await Self.openIfNeeded(url)
        }
        return try await reopen.value
    }

    func exactDraft(_ prompt: String) -> Bool {
        candidates().contains { draft($0)?.utf8.elementsEqual(prompt.utf8) == true }
    }

    /// Return is sent once, only to the same Skydive process and exact verified field.
    func send(_ prompt: String, permitted: () -> Bool) async throws {
        let field = try await prepare()
        guard permitted(), draft(field) == "", try !busy(),
              let source = CGEventSource(stateID: .privateState),
              let down = CGEvent(keyboardEventSource: source, virtualKey: 36, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: 36, keyDown: false),
              AXUIElementSetAttributeValue(field, "AXValue" as CFString, prompt as CFString) == .success else {
            throw Failure(409, "write_failed", "Skydive could not accept the prompt. No Return sent.")
        }
        try await Task.sleep(for: .milliseconds(250))
        guard permitted(), try !busy(), let active = focused(), CFEqual(active, field),
              let actual = draft(active), actual.utf8.elementsEqual(prompt.utf8),
              CGEventSource.flagsState(.combinedSessionState).intersection([.maskCommand, .maskControl, .maskShift, .maskAlternate]).isEmpty else {
            throw Failure(409, "draft_changed", "The editor or draft changed. No Return sent. Check the composer.")
        }
        try validateInstance()
        down.flags = []
        up.flags = []
        down.postToPid(owner.processIdentifier)
        // Match a short key press. Always deliver the paired release.
        try? await Task.sleep(for: .milliseconds(38))
        up.postToPid(owner.processIdentifier)
    }

}
