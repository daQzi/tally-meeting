#if TALLY_OFFICIAL
import SwiftUI
import TallyMeetingCore
import TallySharedCore
import TallySharedUI

/// Inspecting a source is independent of the account's confirmed choice.
struct MeetingCloudSourceView<Details: View>: View {
    let palette: PrismPalette
    let speech: Bool
    let option: MeetingCloudOption
    let current: String
    let requested: Bool
    let needsReview: Bool
    let checking: Bool
    @Binding var showingCloud: Bool
    let setEnabled: @MainActor @Sendable (Bool) -> Void
    let openPlans: () -> Void
    let refresh: () -> Void
    @ViewBuilder let details: () -> Details

    private var title: String {
        speech ? L10n.tr("cloud.voiceTitle", default: "Cloud transcription")
               : L10n.tr("cloud.aiTitle", default: "Cloud AI")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker(title, selection: $showingCloud) {
                Text("Tally Cloud").tag(true)
                Text(speech ? L10n.tr("cloud.localSpeech", default: "Other engines")
                            : L10n.tr("cloud.personal", default: "My models")).tag(false)
            }
            .labelsHidden().pickerStyle(.segmented)
            .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 5) {
                Text(L10n.tr("cloud.current", default: "Current source"))
                Text(current).fontWeight(.semibold).foregroundStyle(palette.homeInk)
            }.font(.system(size: 12)).foregroundStyle(palette.homeMuted)
            if showingCloud {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 8) {
                        Image(systemName: "cloud").foregroundStyle(palette.homeSwitchAccent)
                        Text(title).font(.system(size: 14, weight: .semibold))
                        Spacer()
                        if checking {
                            ProgressView().controlSize(.small)
                        } else {
                            Button(action: refresh) { Image(systemName: "arrow.clockwise").frame(width: 22, height: 22) }
                                .buttonStyle(.plain).foregroundStyle(palette.homeMuted)
                                .help(L10n.tr("managed.refresh", default: "Refresh"))
                                .accessibilityLabel(L10n.tr("managed.refresh", default: "Refresh"))
                        }
                    }
                    Text(speech ? L10n.tr("speech.cloudHint", default: "Transcribe meetings or files without an API key.")
                                : L10n.tr("cloud.aiHint", default: "Meeting notes and live Q&A without an API key."))
                        .foregroundStyle(palette.homeMuted).fixedSize(horizontal: false, vertical: true)
                    if checking && option == .unavailable {
                        Text(L10n.tr("update.checking", default: "Checking…")).foregroundStyle(palette.homeMuted)
                    } else if option == .upgrade {
                        Text(L10n.tr("speech.needsPro", default: "Requires Meeting Pro or Tally Pro"))
                            .foregroundStyle(palette.homeMuted)
                        Button(L10n.tr("cloud.upgrade", default: "Get Meeting Pro"), action: openPlans)
                            .buttonStyle(DingPinButtonStyle(.primary, size: .regular, fullWidth: true, palette: palette))
                    } else if option == .exhausted {
                        Text(L10n.tr("managed.exhausted", default: "No credits left")).foregroundStyle(palette.homeMuted)
                    } else if option == .unavailable {
                        Text(L10n.tr("managed.unavailable", default: "Cloud service unavailable")).foregroundStyle(palette.homeMuted)
                    }
                    if requested || option == .available {
                        Divider()
                        Toggle(L10n.tr("speech.enableCloud", default: "Enable Tally Cloud"),
                               isOn: Binding(get: { requested }, set: { setEnabled($0) }))
                            .toggleStyle(.switch).tint(palette.homeSwitchAccent)
                        if needsReview {
                            Text(L10n.tr("managed.reviewProvider", default: "Review the changed provider."))
                                .foregroundStyle(palette.homeMuted).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    if option == .available || option == .exhausted { details() }
                }
                .font(.system(size: 12)).padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(palette.homeSurface, in: RoundedRectangle(cornerRadius: 14))
                .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(palette.homeBorder, lineWidth: 0.6))
            } else if requested {
                Button(speech ? L10n.tr("cloud.useLocalSpeech", default: "Use another engine")
                              : L10n.tr("cloud.usePersonal", default: "Use my models")) { setEnabled(false) }
                    .buttonStyle(DingPinButtonStyle(.secondary, size: .compact, palette: palette))
            }
        }
    }
}
#endif
