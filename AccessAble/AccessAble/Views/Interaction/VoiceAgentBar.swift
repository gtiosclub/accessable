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
