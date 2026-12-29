import SwiftUI
import TallyMeetingCore
import TallySharedCore

struct CreditUsageList: View {
    let appState: MeetingAppState
    let owner: String
    @State private var items: [MeetingUsageHistory.Entry]?
    @State private var failed = false
    @State private var refresh = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if failed {
                Text(L10n.tr("managed.unavailable", default: "Cloud service unavailable"))
            } else if let items {
                if items.isEmpty {
                    Text(L10n.tr("managed.usageEmpty", default: "No usage yet"))
                } else {
                    Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 6) {
                        ForEach(items.indices, id: \.self) { index in
                            let entry = items[index]
                            GridRow {
                                Text(entry.localTime).foregroundStyle(.secondary)
                                Text(L10n.tr(entry.modelKey, default: entry.model))
                                Text(L10n.tr("managed." + entry.status, default: entry.status))
                                Text(entry.credits, format: .number).gridColumnAlignment(.trailing)
                            }
                        }
                    }
                }
            } else {
                ProgressView().controlSize(.small)
            }
            Button { refresh += 1 } label: {
                Label(L10n.tr("managed.refresh", default: "Refresh"), systemImage: "arrow.clockwise")
            }.buttonStyle(.plain).disabled(items == nil && !failed)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 6)
        .task(id: refresh) {
            items = nil
            failed = false
            guard appState.managedAccountID == owner else { return }
            let token = appState.cloudAccount.currentAccessTokenSnapshot()
            do {
                let usage = try await MeetingCloudTransport.fetchUsage(token: token)
                guard !Task.isCancelled, appState.managedAccountID == owner else { return }
                items = usage.items
            } catch {
                if !Task.isCancelled { failed = true }
            }
        }
    }
}
