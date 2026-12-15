import SwiftUI
import RipcordCore

@MainActor final class ReportWindow: NSObject, NSWindowDelegate {
    private let window: NSWindow

    init(brief: Brief, ticket: Ticket, save: @escaping (String) throws -> Void, cancel: @escaping () -> Void) {
        let view = ReportView(brief: brief, ticket: ticket, save: save, cancel: cancel)
        let host = NSHostingController(rootView: view)
        let window = NSWindow(contentViewController: host)
        self.window = window
        super.init()
        window.title = "QA Report \(ticket.code)"
        window.setContentSize(NSSize(width: 900, height: 556))
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.delegate = self
        window.center()
    }

    func show() {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }

    func hide() {
        window.orderOut(nil)
        NSApp.setActivationPolicy(.accessory)
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        // Hiding the form does not destroy the work in progress.
        hide()
        return false
    }
}
