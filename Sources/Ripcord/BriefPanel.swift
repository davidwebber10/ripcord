import SwiftUI
import RipcordCore

struct BriefPanel: View {
    let brief: Brief
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Label("Instructions", systemImage: "list.number")
                    .font(.headline).accessibilityAddTraits(.isHeader)
                Text(verbatim: brief.instructions)
                    .lineSpacing(3).textSelection(.enabled)
                Divider().padding(.vertical, 6)
                Label("Report format", systemImage: "text.alignleft")
                    .font(.headline).accessibilityAddTraits(.isHeader)
                Text(verbatim: brief.reportFormat)
                    .lineSpacing(3).textSelection(.enabled)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(22)
        }
        .background(.background)
        .frame(minWidth: 290, idealWidth: 380, maxWidth: 440)
    }
}
