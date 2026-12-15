import AppKit
import RipcordCore

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate {
    private var server: LocalServer?
    private var coordinator: Coordinator?
    private var item: NSStatusItem?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let root = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".ripcord", isDirectory: true)
        do {
            let server = try LocalServer(root: root)
            self.server = server
            let manager = Coordinator(journal: try Journal(root: root))
            coordinator = manager
            item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
            manager.onChange = { [weak self] in self?.menu() }
            menu()
            try server.start { request in await manager.handle(request) }
        } catch {
            FileHandle.standardError.write(Data("Ripcord could not start. \(error)\n".utf8))
            NSApp.terminate(nil)
        }
    }

    private func menu() {
        guard let coordinator, let item else { return }
        let active = coordinator.currentJob
        let needsAccess = coordinator.needsAccess
        let symbol = needsAccess ? "exclamationmark.circle" : coordinator.paused ? "pause.circle" : (active == nil ? "paperplane" : "paperplane.fill")
        let icon = NSImage(systemSymbolName: symbol, accessibilityDescription: "Ripcord")
        icon?.isTemplate = true
        item.button?.image = icon
        let message = needsAccess ? "Accessibility access needed" : coordinator.message
        item.button?.toolTip = "Ripcord · \(message)"
        let list = NSMenu()
        list.addItem(withTitle: "Ripcord", action: nil, keyEquivalent: "")
        list.addItem(withTitle: message, action: nil, keyEquivalent: "")
        list.addItem(.separator())
        func add(_ label: String, _ selector: Selector) {
            let entry = list.addItem(withTitle: label, action: selector, keyEquivalent: "")
            entry.target = self
        }
        if needsAccess {
            add("Set up Accessibility…", #selector(access))
            add("Check access again", #selector(checkAccess))
            list.addItem(.separator())
        }
        if active == nil && !coordinator.launching && !coordinator.paused && !needsAccess {
            add("Open Skydive", #selector(launch))
        }
        if active?.mode == .report { add("Show QA report", #selector(show)) }
        if active != nil { add("Stop waiting…", #selector(cancelWait)) }
        add(coordinator.paused ? "Resume requests" : "Pause new requests", #selector(pause))
        add("Show saved jobs", #selector(reveal))
        list.addItem(.separator())
        add("Quit Ripcord", #selector(quit))
        item.menu = list
    }

    @objc private func access() {
        let alert = NSAlert()
        alert.messageText = "Allow Ripcord to submit Skydive jobs"
        alert.informativeText = "The API is private to this Mac login. Apps running as you can request jobs. To enable input, add Ripcord under Privacy & Security → Accessibility. The Finder window shows the app to add. Return to the Ripcord menu to check access."
        alert.addButton(withTitle: "Show app and open Settings")
        alert.addButton(withTitle: "Cancel")
        if alert.runModal() == .alertFirstButtonReturn {
            NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
                NSWorkspace.shared.open(url)
            }
        }
    }
    @objc private func launch() {
        Task { @MainActor [weak self] in
            do { try await self?.coordinator?.launchSkydive() }
            catch {
                let alert = NSAlert()
                alert.messageText = "Couldn’t open Skydive"
                alert.informativeText = String(describing: error)
                alert.runModal()
            }
        }
    }
    @objc private func checkAccess() { menu() }
    @objc private func show() { coordinator?.showWindow() }
    @objc private func pause() { coordinator?.togglePause() }
    @objc private func reveal() {
        NSWorkspace.shared.open(FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".ripcord/jobs"))
    }
    @objc private func quit() { NSApp.terminate(nil) }
    private func confirmCancellation() -> Bool {
        let alert = NSAlert()
        alert.messageText = "Stop waiting for this job?"
        alert.informativeText = "This discards an unsaved report. If Skydive is still working, stop it in Skydive."
        alert.addButton(withTitle: "Keep waiting")
        alert.addButton(withTitle: "Stop waiting")
        return alert.runModal() == .alertSecondButtonReturn
    }
    @objc private func cancelWait() {
        if confirmCancellation() { coordinator?.cancelFromUI() }
    }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if coordinator?.launching == true { return .terminateCancel }
        if coordinator?.currentJob != nil {
            guard confirmCancellation() else { return .terminateCancel }
            coordinator?.cancelFromUI()
        }
        return .terminateNow
    }
    func applicationWillTerminate(_ notification: Notification) { server = nil }
}
