import SwiftUI

/// "Shruthi · Is calling you" at the top of the caller's screen when a volunteer calls (CALLBACK-1).
struct VolunteerRingBanner: View {
    let onAccept: (Volunteer, VolunteerRing) -> Void
    @State private var watcher: VolunteerRingWatcher
    @Environment(\.scenePhase) private var scenePhase
    @AccessibilityFocusState private var acceptFocused: Bool

    init(services: AppServices, onAccept: @escaping (Volunteer, VolunteerRing) -> Void) {
        self.onAccept = onAccept
        _watcher = State(initialValue: VolunteerRingWatcher(
            services: services, alerts: IncomingCallAlerts(haptics: services.haptics)))
    }

    var body: some View {
        Group {
            if let ring = watcher.ring {
                IncomingCallScreen(
                    name: watcher.volunteerName,
                    subtitle: "Volunteer calling you back",
                    avatarUserID: ring.volunteerID,
                    accessibilityLabel: "\(watcher.volunteerName) is calling you",
                    accept: {
                        if let (volunteer, ring) = watcher.accept() { onAccept(volunteer, ring) }
                    },
                    decline: { watcher.decline() },
                    acceptFocus: $acceptFocused
                )
                .id(ring.id)
                .transition(.opacity)
                .accessibilityAddTraits(.isModal)
                .task(id: ring.id) {
                    try? await Task.sleep(for: .milliseconds(300))
                    acceptFocused = true
                }
            }
        }
        .animation(.easeInOut(duration: 0.25), value: watcher.ring?.id)
        .task(id: scenePhase == .active) {
            if scenePhase == .active { await watcher.listen() }
        }
    }
}
