import AppKit
import SwiftUI

/// Keep Markdown punctuation and pasted text intact, independent of Mac smart typing preferences.
struct PlainReportEditor: NSViewRepresentable {
    @Binding var text: String

    @MainActor final class Delegate: NSObject, NSTextViewDelegate {
        var binding: Binding<String>
        init(_ binding: Binding<String>) { self.binding = binding }

        func textDidChange(_ notification: Notification) {
            if let input = notification.object as? NSTextView {
                binding.wrappedValue = input.string
            }
        }
    }

    func makeCoordinator() -> Delegate { Delegate($text) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        scroll.drawsBackground = false
        guard let editor = scroll.documentView as? NSTextView else { return scroll }
        editor.isRichText = false
        editor.importsGraphics = false
        editor.isAutomaticDashSubstitutionEnabled = false
        editor.isAutomaticQuoteSubstitutionEnabled = false
        editor.isAutomaticTextReplacementEnabled = false
        editor.isAutomaticSpellingCorrectionEnabled = false
        editor.isContinuousSpellCheckingEnabled = false
        editor.isAutomaticLinkDetectionEnabled = false
        editor.allowsUndo = true
        editor.drawsBackground = false
        editor.font = .preferredFont(forTextStyle: .body)
        editor.textColor = .textColor
        editor.setAccessibilityLabel("Report")
        editor.delegate = context.coordinator
        editor.string = text
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.binding = $text
        if let editor = scroll.documentView as? NSTextView, editor.string != text {
            editor.string = text
        }
    }
}
