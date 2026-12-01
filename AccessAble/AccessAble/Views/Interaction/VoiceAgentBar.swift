import SwiftUI

extension EnvironmentValues {
    /// The app-wide Claude voice assistant, set by `MainFlowView`; nil before it starts.
    @Entry var voiceAgent: VoiceAgentViewModel? = nil
}

/// Owner: User Interaction (3.1). The red Figma "Mute" microphone, wired to the voice assistant:
/// tapping it starts or stops listening for commands. Without a Claude API key it opens Settings.
struct VoiceAgentMicButton: View {
    @Environment(\.voiceAgent) private var agent
    @Environment(AppRouter.self) private var router

    var body: some View {
        MicButton(isMuted: agent?.isMuted ?? true, hint: hint) {
            Haptics.play(.selection)
            guard let agent else { return }
            if agent.status == .needsKey {
                AccessibilityNotification.Announcement("Add a Claude API key in Settings to use the voice assistant").post()
                router.push(.settings)
                return
            }
            Task {
                await agent.toggleMute()
                AccessibilityNotification.Announcement(agent.isMuted ? "Voice assistant muted" : "Voice assistant listening").post()
            }
        }
        .accessibilityLabel(label)
    }

    private var label: String {
        guard let agent, agent.status != .needsKey else { return "Voice assistant" }
        return agent.isMuted ? "Unmute voice assistant" : "Mute voice assistant"
    }

    private var hint: LocalizedStringKey {
        guard let agent else { return "" }
        if agent.status == .needsKey { return "Opens Settings to add a Claude API key" }
        return agent.isMuted ? "Starts listening for commands" : "Stops listening until you unmute"
    }
}

/// Owner: User Interaction (3.1). A caption above the voice assistant's microphone: the words
/// as the user speaks, then "Working on it…", the question it is waiting on, and its last reply.
/// Hidden while there is nothing to show.
struct VoiceAgentCaption: View {
    @Environment(\.voiceAgent) private var agent

    var body: some View {
        if let agent, let text = text(for: agent) {
            Text(text)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.white)
                .multilineTextAlignment(.leading)
                .lineLimit(3)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(.black.opacity(0.85), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .animation(.easeInOut(duration: 0.2), value: agent.status)
                // The live words aren't read out, or VoiceOver would talk over the user; replies
                // are already spoken.
                .accessibilityHidden(true)
        }
    }

    private func text(for agent: VoiceAgentViewModel) -> String? {
        switch agent.status {
        case .hearing(let words): words
        case .thinking: "Working on it…"
        case .confirming(let question): question
        case .unavailable(let reason): reason
        case .listening: agent.lastReply ?? "Listening… say a command"
        case .muted: "Voice assistant muted. Tap the mic to listen."
        case .starting: "Starting voice assistant…"
        case .needsKey: "Tap the mic to add a Claude API key"
        case .pausedForDictation: nil
        }
    }
}
