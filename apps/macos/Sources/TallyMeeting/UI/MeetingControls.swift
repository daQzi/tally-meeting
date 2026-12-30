import SwiftUI
import TallySharedUI

struct MeetingButtonStyle: ButtonStyle {
    enum Kind { case toolbar, row, record, stage, stop }
    var kind: Kind = .toolbar
    @Environment(\.colorScheme) private var scheme
    @Environment(\.isEnabled) private var enabled
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        let paper = scheme == .dark ? BrushedReelTokens.dark : BrushedReelTokens.light
        let background: Color = switch kind {
        case .row: .clear
        case .toolbar: paper.surface
        case .stage: .white.opacity(0.1)
        case .record: .white
        case .stop: BrushedReelTokens.light.stateAlert
        }
        let foreground: Color = switch kind {
        case .record: BrushedReelTokens.light.ink
        case .stage, .stop: .white
        default: paper.ink
        }
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        let large = kind == .record || kind == .stop || kind == .stage
        return configuration.label
            .font(.system(size: large ? 14 : 13, weight: large ? .semibold : .medium))
            .foregroundStyle(foreground)
            .padding(.horizontal, kind == .row ? 0 : large ? 20 : 13)
            .frame(minHeight: kind == .row ? 0 : large ? 44 : 34)
            .background(background, in: shape)
            .overlay(shape.fill(foreground.opacity(configuration.isPressed ? 0.13 : hovered ? 0.06 : 0)).allowsHitTesting(false))
            .overlay(shape.strokeBorder(kind == .toolbar ? paper.engraveDark : kind == .stage ? .white.opacity(0.14) : .clear, lineWidth: 0.8))
            .contentShape(shape)
            .onHover { hovered = $0 }
            .opacity(enabled ? 1 : 0.5)
    }
}

/// A tab changes the visible pane only. Changing the active provider still requires consent.
struct MeetingSegments<Value: Hashable>: View {
    let title: String
    let values: [Value]
    @Binding var selection: Value
    let label: (Value) -> String
    var symbol: (Value) -> String? = { _ in nil }
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let paper = scheme == .dark ? BrushedReelTokens.dark : BrushedReelTokens.light
        HStack(spacing: 4) {
            ForEach(values, id: \.self) { value in
                let selected = value == selection
                Button {
                    if !selected { selection = value }
                } label: {
                    HStack(spacing: 7) {
                        if let icon = symbol(value) { Image(systemName: icon) }
                        Text(label(value)).multilineTextAlignment(.center)
                    }
                    .font(.system(size: 13, weight: selected ? .semibold : .medium))
                    .foregroundStyle(selected ? paper.meetingAccent : paper.secondary)
                    .padding(.horizontal, 6).padding(.vertical, 7)
                    .frame(maxWidth: .infinity, minHeight: 34)
                    .background(selected ? paper.surface : .clear, in: RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(selected ? paper.engraveDark : .clear, lineWidth: 0.7))
                }
                .buttonStyle(MeetingButtonStyle(kind: .row))
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(4)
        .background(paper.well, in: RoundedRectangle(cornerRadius: 12))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
    }
}

struct MeetingChoice<Value: Hashable>: View {
    let title: String
    @Binding var selection: Value
    let options: [(Value, String)]
    var width: CGFloat? = 258
    @Environment(\.colorScheme) private var scheme
    @Environment(\.isEnabled) private var enabled
    @State private var hovered = false

    var body: some View {
        let paper = scheme == .dark ? BrushedReelTokens.dark : BrushedReelTokens.light
        let current = options.first(where: { $0.0 == selection })?.1 ?? "—"
        let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
        Menu {
            Picker(title, selection: $selection) {
                ForEach(options, id: \.0) { option in Text(option.1).tag(option.0) }
            }.pickerStyle(.inline)
        } label: {
            HStack(spacing: 8) {
                Text(current).lineLimit(1).truncationMode(.middle).foregroundStyle(paper.ink)
                Spacer(minLength: 0)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 11, weight: .semibold)).foregroundStyle(paper.secondary)
            }
            .font(.system(size: 13, weight: .medium))
            .padding(.horizontal, 12).frame(width: width, height: 34)
            .background(paper.well, in: shape)
            .overlay(shape.strokeBorder(hovered && enabled ? paper.meetingAccent : paper.engraveDark, lineWidth: 0.8))
            .contentShape(shape)
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
        .onHover { hovered = $0 }.opacity(enabled ? 1 : 0.5)
        .accessibilityLabel(title).accessibilityValue(current).help(current)
    }
}

struct MeetingEmptyState: View {
    let symbol: String
    let message: String
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let paper = scheme == .dark ? BrushedReelTokens.dark : BrushedReelTokens.light
        VStack(spacing: 12) {
            Image(systemName: symbol).font(.system(size: 24)).foregroundStyle(paper.meetingAccent)
                .frame(width: 52, height: 52).background(paper.meetingAccentSoft, in: Circle())
            Text(message).font(.body).foregroundStyle(paper.secondary)
        }
        .frame(maxWidth: .infinity, minHeight: 186)
        .background(paper.surface, in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(paper.engraveDark, lineWidth: 0.6))
    }
}
