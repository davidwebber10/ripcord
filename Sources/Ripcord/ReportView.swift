import SwiftUI
import RipcordCore

struct ReportView: View {
    let brief: Brief
    let ticket: Ticket
    let save: (String) throws -> Void
    let cancel: () -> Void
    @State private var report = ""
    @State private var issue: String?
    @State private var confirming = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 14) {
                Image(systemName: "paperplane.fill")
                    .font(.title2)
                    .foregroundStyle(.white)
                    .frame(width: 40, height: 40)
                    .background(.indigo.gradient, in: .rect(cornerRadius: 12))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Ripcord").font(.subheadline).foregroundStyle(.secondary)
                    Text(verbatim: brief.title).font(.title2).fontWeight(.medium)
                }
                Spacer()
                Label("Local report", systemImage: "lock").foregroundStyle(.secondary)
            }.padding(22)
            Divider()
            HStack(spacing: 0) {
                BriefPanel(brief: brief)
                Divider()
                VStack(alignment: .leading, spacing: 12) {
                    Text("Report").font(.headline).accessibilityAddTraits(.isHeader)
                    PlainReportEditor(text: $report)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .padding(10)
                        .background(.background, in: .rect(cornerRadius: 10))
                        .overlay { RoundedRectangle(cornerRadius: 10).stroke(.separator) }
                    if let issue {
                        Label(issue, systemImage: "exclamationmark.triangle").foregroundStyle(.red)
                    }
                }.padding(22)
            }
            Divider()
            HStack {
                Button("Stop waiting") { confirming = true }
                    .confirmationDialog("Stop waiting for this report?", isPresented: $confirming) {
                        Button("Stop waiting", role: .destructive) { cancel() }
                    } message: { Text("The unsaved report will be discarded. Stop any ongoing task separately in Skydive.") }
                Spacer()
                Text("Save to return the report to the caller.").foregroundStyle(.secondary)
                Button("Save report", systemImage: "checkmark") {
                    do { try save(report) }
                    catch { issue = (error as? Failure)?.message ?? "Couldn’t save the report. Keep this window open and try again." }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .keyboardShortcut("s", modifiers: .command)
                .disabled(report.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }.padding(.horizontal, 22).padding(.vertical, 14)
        }
        .frame(minWidth: 720, minHeight: 414)
    }
}
