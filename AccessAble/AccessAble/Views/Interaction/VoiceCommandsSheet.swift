import SwiftUI

/// Owner: User Interaction (3.1). "Voice Commands", opened by the ear button: what you can
/// say. Shown full screen with a back chevron. On the trip screen, `onTry` lets the
/// commands that work there be tried by tapping them.
struct VoiceCommandsSheet: View {
    var onTry: ((VoiceCommandHint) -> Void)?
    var onSimulateBlockedRoute: (() -> Void)?
    /// Lists the report command; only where reporting is available.
    var listsReport = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 36) {
                VStack(alignment: .leading, spacing: 24) {
                    ScreenHeader(title: "Voice Commands") { dismiss() }
                    Text(onTry == nil
                         ? "These are the commands you can tell the AI assistant to complete tasks for you."
                         : "These are the commands you can tell the AI assistant to complete tasks for you. Tap one to try it.")
                        .font(.body)
                        .foregroundStyle(Theme.textOffWhite)
                }

                ForEach(VoiceCommandHint.Section.allCases) { section in
                    commandSection(section)
                }

                if let onSimulateBlockedRoute {
                    VStack(alignment: .leading, spacing: 16) {
                        Text("Preview")
                            .font(.title.bold())
                            .accessibilityAddTraits(.isHeader)
                        Button("Show a blocked route alert", action: onSimulateBlockedRoute)
                            .buttonStyle(.pill(.outline))
                    }
                    .foregroundStyle(Theme.textOffWhite)
                }
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 32)
        }
        .background(Color.black.ignoresSafeArea())
        .accessibilityAction(.escape) { dismiss() }
    }

    private func commandSection(_ section: VoiceCommandHint.Section) -> some View {
        let commands = VoiceCommandHint.allCases.filter { $0.section == section && (listsReport || $0 != .reportProblem) }
        return VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 2) {
                Text(section.rawValue)
                    .font(.title.bold())
                    .accessibilityAddTraits(.isHeader)
                Text(section.context)
                    .font(.subheadline)
                    .foregroundStyle(Theme.lightGrey)
            }
            .foregroundStyle(Theme.textOffWhite)

            VStack(spacing: 0) {
                ForEach(Array(commands.enumerated()), id: \.element) { index, command in
                    commandRow(command)
                    if index < commands.count - 1 {
                        Rectangle()
                            .fill(Theme.goodButton)
                            .frame(height: 1)
                            .accessibilityHidden(true)
                    }
                }
            }
            .background(Theme.darkGrey, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
    }

    @ViewBuilder
    private func commandRow(_ command: VoiceCommandHint) -> some View {
        let content = HStack {
            Text(command.phrases.map { "\u{201C}\($0)\u{201D}" }.joined(separator: " / "))
                .font(.body)
                .foregroundStyle(Theme.textOffWhite)
                .multilineTextAlignment(.leading)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 12)
        .frame(minHeight: AccessibilityMetrics.minimumTapTarget)
        .contentShape(Rectangle())

        if let onTry, command.canTryOnTrip {
            Button { onTry(command) } label: { content }
                .buttonStyle(.plain)
                .accessibilityHint("\(command.summary) Tries this command now.")
        } else {
            content
                .accessibilityElement(children: .combine)
                .accessibilityHint(command.summary)
        }
    }
}

#Preview("From the landing page") {
    VoiceCommandsSheet()
        .preferredColorScheme(.dark)
}

#Preview("On a trip") {
    VoiceCommandsSheet(onTry: { _ in }, onSimulateBlockedRoute: {})
        .preferredColorScheme(.dark)
}
