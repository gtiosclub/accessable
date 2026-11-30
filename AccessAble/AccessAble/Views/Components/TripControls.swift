import SwiftUI

enum TripControl: Hashable {
    case callHelp
    case microphone
    case pauseTrip
}

/// Bottom panel on the trip screen (Figma "Bottom Nav"): Call Help, microphone, Exit Trip.
/// Exit Trip opens the Trip Paused card, where the trip can be continued or ended.
/// Controls in `disabled` are dimmed and inert.
struct TripControlPanel: View {
    var isMicMuted: Bool
    var disabled: Set<TripControl> = []
    var onCallHelp: () -> Void = {}
    var onMicrophone: () -> Void = {}
    var onPauseTrip: () -> Void = {}
    /// After arriving there's nothing left to pause, so the button ends the trip instead.
    var hasArrived = false
    var onEndTrip: () -> Void = {}

    var body: some View {
        VStack(spacing: 16) {
            HStack(spacing: 16) {
                AgentButton("Call Help", action: onCallHelp)
                    .buttonStyle(.pill(.primary))
                    .disabled(disabled.contains(.callHelp))
                    .accessibilityHint("Video call a volunteer")

                MicButton(isMuted: isMicMuted, action: onMicrophone)
                    .disabled(disabled.contains(.microphone))
            }
            if hasArrived {
                AgentButton("End Trip", action: onEndTrip)
                    .buttonStyle(.pill(.primary))
                    .accessibilityHint("Ends the trip and goes back to the start")
            } else {
                // Figma calls it Exit Trip; it pauses first and the Trip Paused card ends it.
                AgentButton("Exit Trip", action: onPauseTrip)
                    .buttonStyle(.pill(.destructive))
                    .disabled(disabled.contains(.pauseTrip))
                    .accessibilityHint("Pauses the trip and opens settings, continue, exit, and call help")
            }
        }
        .padding(24)
        .background(
            UnevenRoundedRectangle(topLeadingRadius: 40, topTrailingRadius: 40, style: .continuous)
                .fill(.black)
                .ignoresSafeArea(edges: .bottom)
        )
    }
}

/// Stack of recent spoken announcements above the control panel (Figma "Instructions").
/// Newest is at the bottom at full strength; older ones fade.
struct AnnouncementStack: View {
    let announcements: [TripAnnouncement]

    var body: some View {
        VStack(spacing: 16) {
            ForEach(Array(announcements.enumerated()), id: \.element.id) { index, announcement in
                let isOld = index < announcements.count - 1
                let isWarning = announcement.kind == .warning
                Text(announcement.text)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(isWarning ? .white : .black)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 24)
                    .padding(.vertical, 8)
                    .background(
                        isWarning ? Theme.red : Theme.goodButton,
                        in: RoundedRectangle(cornerRadius: 16, style: .continuous)
                    )
                    .frame(maxWidth: 354)
                    .opacity(isOld ? 0.7 : 1)
                    .accessibilityLabel(isWarning ? "Warning: \(announcement.text)" : announcement.text)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .frame(maxWidth: .infinity)
        .animation(.easeOut(duration: 0.25), value: announcements)
    }
}

#if DEBUG
#Preview {
    ZStack(alignment: .bottom) {
        CameraBackdrop()
        VStack(spacing: 16) {
            AnnouncementStack(announcements: MapsPreviewData.announcements).padding(.horizontal, 24)
            TripControlPanel(isMicMuted: true)
        }
    }
}
#endif
