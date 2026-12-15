import AppKit
import ApplicationServices
import RipcordCore

/// The only code that interacts with Skydive. Never type to the desktop or use the clipboard.
@MainActor
struct SkyDriver {
    static let bundleID = "com.openai.sky.dive"
    private let owner: NSRunningApplication
    private let app: AXUIElement

    init() throws {
        guard AXIsProcessTrusted(), CGPreflightPostEventAccess() else {
            throw Failure(503, "accessibility_required", "macOS has not granted this process Accessibility access.")
        }
        let candidates = NSRunningApplication.runningApplications(withBundleIdentifier: Self.bundleID)
        guard candidates.count == 1, let owner = candidates.first, !owner.isTerminated,
              let actual = owner.bundleURL?.resolvingSymlinksInPath().path else {
            throw Failure(503, "launcher_missing", "Open one instance of Skydive in text mode.")
        }
        let locations = [
            FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex/skydive/Skydive.app"),
            URL(filePath: "/Applications/ChatGPT.app/Contents/Resources/Skydive.app"),
            URL(filePath: "/Applications/Codex.app/Contents/Resources/Skydive.app")
        ]
        guard locations.contains(where: { $0.resolvingSymlinksInPath().path == actual }) else {
            throw Failure(503, "unknown_app", "Skydive is not in a recognized installation location.")
        }
        self.owner = owner
        app = AXUIElementCreateApplication(owner.processIdentifier)
        AXUIElementSetMessagingTimeout(app, 0.65)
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
    func freshSession() async throws -> SkyDriver {
        try await showComposer()
        _ = try inspect()
        try await Task.sleep(for: .milliseconds(160))
        try Task.checkCancellation()
        guard let url = owner.bundleURL, try draft(inspect()) == "", owner.terminate() else {
            throw Failure(409, "relaunch_refused", "Could not safely reopen Skydive.")
        }
        // Once quit has been requested, always attempt to restore the app even on cancellation.
        let reopen = Task { @MainActor in
            for _ in 0..<50 {
                if owner.isTerminated { break }
                try await Task.sleep(for: .milliseconds(100))
            }
            guard owner.isTerminated else { throw Failure(409, "quit_timeout", "Skydive did not quit. Nothing was forced.") }
            if NSRunningApplication.runningApplications(withBundleIdentifier: Self.bundleID).isEmpty {
                _ = try await NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
            }
            for _ in 0..<60 {
                try await Task.sleep(for: .milliseconds(150))
                if let driver = try? SkyDriver(), (try? driver.readiness()) != nil { return driver }
            }
            throw Failure(503, "relaunch_incomplete", "Skydive reopened without an idle, focused text field.")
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
