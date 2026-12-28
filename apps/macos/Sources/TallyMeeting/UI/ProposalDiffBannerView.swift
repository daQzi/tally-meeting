import SwiftUI
import TallyMeetingCore
import TallySharedUI

/// Flight Deck 风格待审阅修订横幅（展示来自 Chat / CLI / MCP 的 Proposal Unified Diff，绝不静默覆写）
struct ProposalDiffBannerView: View {
    let proposals: [MeetingProposalRecord]
    let currentSummary: String
    let currentMemo: String
    let palette: PrismPalette
    let paper: BrushedReelTokens.Palette
    var onApply: (String) -> Void
    var onDecline: (String) -> Void

    @State private var expandedProposalID: String?

    var body: some View {
        if !proposals.isEmpty {
            VStack(spacing: 8) {
                ForEach(proposals) { proposal in
                    proposalCard(proposal)
                }
            }
        }
    }

    private func proposalCard(_ proposal: MeetingProposalRecord) -> some View {
        let isExpanded = expandedProposalID == proposal.id
        let baseText = proposal.kind == "memo" ? currentMemo : currentSummary
        let diffLines = UnifiedDiffBuilder.diffLines(oldText: baseText, newText: proposal.proposedContent)
        let addedCount = diffLines.filter { $0.kind == .added }.count
        let removedCount = diffLines.filter { $0.kind == .removed }.count
        let sourceLabel: String = switch proposal.source.lowercased() {
        case "mcp": "MCP Agent"
        case "cli": "本地 CLI"
        default: "AI Chat"
        }

        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Circle()
                    .fill(paper.meetingAccent)
                    .frame(width: 7, height: 7)

                VStack(alignment: .leading, spacing: 1) {
                    Text("有 1 条待审阅的\(proposal.kindDisplayName)修订（来自 \(sourceLabel)）")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(paper.ink)
                    Text("+\(addedCount) / -\(removedCount) 行变更 · 审阅通过前不会改动原文")
                        .font(.system(size: 11).monospacedDigit())
                        .foregroundStyle(paper.secondary)
                }

                Spacer(minLength: 8)

                Button(isExpanded ? "收起 Diff" : "查看 Diff") {
                    withAnimation(.easeInOut(duration: 0.18)) {
                        expandedProposalID = isExpanded ? nil : proposal.id
                    }
                }
                .buttonStyle(DingPinButtonStyle(.subtle, size: .compact, palette: palette))

                Button("拒绝") {
                    onDecline(proposal.id)
                }
                .buttonStyle(DingPinButtonStyle(.secondary, size: .compact, palette: palette))

                Button("应用修订") {
                    onApply(proposal.id)
                }
                .buttonStyle(DingPinButtonStyle(.primary, size: .compact, palette: palette))
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)

            if isExpanded {
                Rectangle().fill(paper.engraveDark).frame(height: 0.5)
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 1) {
                        ForEach(diffLines) { line in
                            HStack(alignment: .top, spacing: 6) {
                                Text(line.prefix)
                                    .font(.system(size: 11, weight: .bold, design: .monospaced))
                                    .foregroundStyle(lineTint(line.kind))
                                    .frame(width: 12, alignment: .center)
                                Text(line.text.isEmpty ? " " : line.text)
                                    .font(.system(size: 11.5, design: .monospaced))
                                    .foregroundStyle(line.kind == .context ? paper.secondary : paper.ink)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .textSelection(.enabled)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 2)
                            .background(lineBackground(line.kind))
                        }
                    }
                    .padding(.vertical, 6)
                }
                .frame(maxHeight: 210)
                .background(paper.plateTop)
            }
        }
        .background(paper.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(paper.meetingAccent.opacity(0.55), lineWidth: 0.9)
        )
    }

    private func lineTint(_ kind: UnifiedDiffBuilder.LineKind) -> Color {
        switch kind {
        case .added: return paper.stateOk
        case .removed: return paper.stateAlert
        case .context: return paper.tertiary
        }
    }

    private func lineBackground(_ kind: UnifiedDiffBuilder.LineKind) -> Color {
        switch kind {
        case .added: return paper.stateOk.opacity(0.11)
        case .removed: return paper.stateAlert.opacity(0.11)
        case .context: return Color.clear
        }
    }
}
