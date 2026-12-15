import AppKit
import RipcordCore

@main
enum Entry {
    @MainActor static func main() {
        umask(0o077)
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.setActivationPolicy(.accessory)
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}
