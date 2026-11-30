import CoreLocation
import SwiftUI

/// Owner: Maps (2.x) + Interaction (3.x). The walking screen: the live camera or the map,
/// spoken announcements as red (obstacles) and cyan (directions) bars, and Call Help /
/// microphone / Exit Trip. Exit Trip pauses and opens the Trip Paused card, which ends it.
///
/// With services it walks a real trip (`TripSessionViewModel`): the camera behind it is the
/// real camera pipeline, with none of the camera screen's own controls, and obstacle
/// warnings carry on in map view. Without services (previews) it shows only what is added.
struct ActiveTripView: View {
    @Environment(AppRouter.self) private var router
    @State private var session: TripSessionViewModel
    @State private var showsCommands = false
    private let services: AppServices?

    init(plan: TripPlan, services: AppServices? = nil) {
        _session = State(initialValue: TripSessionViewModel(plan: plan, services: services))
        self.services = services
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            background

            VStack(spacing: 16) {
                VStack(spacing: 10) {
                    topBar
                        .padding(.horizontal, 24)
                        .padding(.vertical, 8)
                    if let status = session.directionsStatus {
                        Text(status)
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.white)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .background(.black.opacity(0.7), in: Capsule())
                            .padding(.horizontal, 24)
                            .accessibilityAddTraits(.updatesFrequently)
                    }
                }
                .accessibilityHidden(session.isRouteBlocked || session.isPaused)
                .environment(\.agentControlsHidden, session.isRouteBlocked || session.isPaused)

                Spacer()

                if session.isRouteBlocked {
                    // Route Blocked Ahead replaces the panel: the user has to choose before going on.
                    RouteBlockedCard(
                        postsAnnouncement: !session.isSpokenByEngine,
                        onCallHelp: callHelp,
                        onReroute: {
                            Haptics.play(.selection)
                            session.reroute()
                        },
                        onExit: pauseTrip,
                        onContinue: continueWalking
                    )
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                } else {
                    VStack(spacing: 16) {
                        AnnouncementStack(announcements: session.announcements)
                            .padding(.horizontal, 24)
                        if let state = voiceState {
                            voiceCaption(state)
                                .padding(.horizontal, 24)
                                .transition(.opacity)
                        }
                        TripControlPanel(
                            isMicMuted: session.isMicOff,
                            onCallHelp: callHelp,
                            onMicrophone: {
                                Haptics.play(.selection)
                                Task { await session.toggleMicrophone() }
                            },
                            onExitTrip: pauseTrip
                        )
                    }
                    .accessibilityHidden(session.isPaused)
                    .environment(\.agentControlsHidden, session.isPaused)
                }
            }

            if session.isPaused {
                Color.black.opacity(0.55)
                    .ignoresSafeArea()
                    .accessibilityHidden(true)
                TripPausedCard(
                    isRecording: session.plan.isRecording,
                    onContinue: continueWalking,
                    onExit: {
                        session.exit()
                        router.popToRoot()
                    },
                    onSettings: { router.push(.settings) },
                    onCallHelp: callHelp
                )
                .padding(.horizontal, 24)
                .frame(maxHeight: .infinity)
                .transition(.scale(scale: 0.95).combined(with: .opacity))
            }
        }
        .animation(.easeInOut(duration: 0.25), value: session.isPaused)
        .animation(.easeInOut(duration: 0.25), value: session.isRouteBlocked)
        .animation(.easeInOut(duration: 0.25), value: session.showsMap)
        .gesture(TwoFingerSwipe(direction: .left, action: switchView))
        .accessibilityAction(named: session.showsMap ? "Show camera view" : "Show map view", switchView)
        .animation(.easeInOut(duration: 0.2), value: voiceState)
        .toolbar(.hidden, for: .navigationBar)
        .task {
            session.onCallHelp = { router.push(.callHelp) }
            await session.run()
        }
        // Trip information loaded / missing or invalid (no route, no Precise Location).
        .onChange(of: session.directions?.route != nil) { _, hasRoute in
            if hasRoute { Haptics.play(.success) }
        }
        .onChange(of: session.directions.map { $0.routeErrorMessage != nil || $0.needsLocationAccess } ?? false) { _, failed in
            if failed { Haptics.play(.error) }
        }
        .onChange(of: session.latestAnnouncement) { _, announcement in
            // On a real trip the announcement engine has already spoken it, through VoiceOver
            // when that is on; posting it again would read it twice.
            guard let announcement, !session.isSpokenByEngine else { return }
            AccessibilityNotification.Announcement(announcement.text).post()
        }
        .fullScreenCover(isPresented: $showsCommands) {
            VoiceCommandsSheet(
                onTry: { command in
                    showsCommands = false
                    switch command {
                    case .pauseTrip: pauseTrip()
                    case .callHelp: callHelp()
                    default: session.run(command)
                    }
                },
                onSimulateBlockedRoute: {
                    showsCommands = false
                    session.simulateBlockedRoute()
                }
            )
        }
    }

    // MARK: - Actions

    private func callHelp() {
        Haptics.play(.medium)
        router.push(.callHelp)
    }

    private func pauseTrip() {
        Haptics.play(.medium)
        session.pause()
    }

    private func continueWalking() {
        Haptics.play(.success)
        session.resume()
    }

    /// Camera ↔ map by two-finger swipe or the VoiceOver action.
    private func switchView() {
        Haptics.play(.light)
        session.showsMap.toggle()
    }

    private enum VoiceState: Equatable {
        case listening(String)
        case answering
        case lookingAgain
    }

    private var voiceState: VoiceState? {
        if let heard = session.heard { return .listening(heard) }
        if session.isLookingAgain { return .lookingAgain }
        if session.isAnswering { return .answering }
        return nil
    }

    /// What the mic is doing: the words as they are heard, then thinking.
    private func voiceCaption(_ state: VoiceState) -> some View {
        HStack(spacing: 10) {
            switch state {
            case .listening(let heard):
                Image(systemName: "waveform")
                    .foregroundStyle(Theme.red)
                    .symbolEffect(.variableColor.iterative)
                Text(heard.isEmpty ? "Listening…" : heard)
                    .lineLimit(2)
            case .answering:
                ProgressView().tint(.white)
                Text("Thinking…")
            case .lookingAgain:
                ProgressView().tint(.white)
                Text("Looking… turn slowly")
            }
            Spacer(minLength: 0)
        }
        .font(.callout.weight(.medium))
        .foregroundStyle(.white)
        .padding(.horizontal, 18)
        .padding(.vertical, 10)
        .background(.black.opacity(0.75), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(.white.opacity(0.4)))
        // VoiceOver users hear the reply when it comes; the live words would talk over them.
        .accessibilityHidden(true)
    }

    /// The live camera, or the map with the real route once there is one. Leaving the camera
    /// view doesn't stop obstacle warnings: the session holds the camera for the whole trip.
    @ViewBuilder
    private var background: some View {
        if session.showsMap {
            CampusMap(
                routeLine: session.directions?.route?.coordinates.map {
                    CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude)
                } ?? (services == nil ? SampleContent.sampleRouteLine : nil),
                destination: session.plan.place
            )
        } else if let services {
            LiveSceneView(services: services, mode: .walk, chrome: .cameraOnly)
        } else {
            CameraBackdrop()
        }
    }

    private var topBar: some View {
        HStack(alignment: .top, spacing: 12) {
            viewToggle
            Spacer(minLength: 0)
            if session.plan.isRecording {
                Label("Recording", systemImage: "record.circle")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(Theme.red, in: Capsule())
                    .padding(.top, 14)
                    .accessibilityLabel("Recording route")
                Spacer(minLength: 0)
            }
            CircleIconButton(systemImage: "ear", label: "Voice commands") {
                Haptics.play(.selection)
                showsCommands = true
            }
        }
    }

    /// Map pin on the camera; an outlined camera on the map. Also switched by a two-finger
    /// swipe or the VoiceOver action.
    @ViewBuilder
    private var viewToggle: some View {
        if session.showsMap {
            CircleIconButton(
                systemImage: "camera",
                label: "Camera view",
                hint: "Obstacle warnings continue in both views",
                fill: .black,
                foreground: Theme.goodButton,
                border: Theme.cameraToggleBorder,
                action: switchView
            )
        } else {
            CircleIconButton(
                systemImage: "mappin.and.ellipse",
                label: "Map view",
                hint: "Obstacle warnings continue in both views",
                action: switchView
            )
        }
    }
}

struct TripPausedCard: View {
    let isRecording: Bool
    let onContinue: () -> Void
    let onExit: () -> Void
    let onSettings: () -> Void
    let onCallHelp: () -> Void

    @AccessibilityFocusState private var isTitleFocused: Bool

    var body: some View {
        VStack(spacing: 16) {
            Text("Trip Paused")
                .font(.largeTitle.bold())
                .accessibilityAddTraits(.isHeader)
                .accessibilityFocused($isTitleFocused)
            Text(message)
                .font(.title2)
                .multilineTextAlignment(.center)
            AgentButton("Continue Walking", action: onContinue)
                .buttonStyle(.pill(.primary))
            // Ending a trip by voice asks first: a misheard word mustn't drop the route.
            AgentButton("Exit Trip", needsConfirmation: true, action: onExit)
                .buttonStyle(.pill(.destructive))
                .accessibilityHint(isRecording ? "Ends the trip and saves the recorded route" : "Ends the trip")
            HStack(spacing: 16) {
                AgentButton("Settings", action: onSettings)
                    .buttonStyle(.pill(.outline))
                AgentButton("Call Help", action: onCallHelp)
                    .buttonStyle(.pill(.outline))
            }
        }
        .foregroundStyle(Theme.textOffWhite)
        .padding(24)
        .background(.black, in: RoundedRectangle(cornerRadius: 32, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 32, style: .continuous)
                .strokeBorder(Theme.textOffWhite, lineWidth: 3)
        )
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
        .onAppear { isTitleFocused = true }
    }

    private var message: String {
        isRecording
            ? "Recorded new trip will be paused here; will be continued if continued walking, and will be saved if exit trip now."
            : "Directions are paused here. Continue walking when you're ready, or exit the trip."
    }
}

/// Route Blocked Ahead: replaces the bottom panel, since the user has to choose before going on.
struct RouteBlockedCard: View {
    /// False when the announcement engine says "Route blocked ahead" itself.
    var postsAnnouncement = true
    let onCallHelp: () -> Void
    let onReroute: () -> Void
    /// Exit Trip: pauses and opens the Trip Paused card, as on the bottom panel.
    let onExit: () -> Void
    let onContinue: () -> Void

    @AccessibilityFocusState private var isTitleFocused: Bool

    var body: some View {
        BottomCard {
            VStack(spacing: 16) {
                Text("Route Blocked Ahead")
                    .font(.largeTitle.bold())
                    .multilineTextAlignment(.center)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityFocused($isTitleFocused)
                Text("Would you like a safer route?")
                    .font(.title2)
                    .multilineTextAlignment(.center)
                AgentButton("Call Help", action: onCallHelp)
                    .buttonStyle(.pill(.outline))
                AgentButton("Re-Route", action: onReroute)
                    .buttonStyle(.pill(.destructive))
                    .accessibilityHint("Finds a safer route")
                AgentButton("Exit Trip", action: onExit)
                    .buttonStyle(.pill(.destructive))
                    .accessibilityHint("Pauses the trip and asks whether to end it")
                AgentButton("Continue Walking", action: onContinue)
                    .buttonStyle(.pill(.primary))
            }
            .frame(maxWidth: .infinity)
        }
        .foregroundStyle(Theme.textOffWhite)
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
        .onAppear {
            isTitleFocused = true
            if postsAnnouncement {
                AccessibilityNotification.Announcement("Route blocked ahead").post()
            }
        }
    }
}

#Preview("Walking") {
    NavigationStack {
        ActiveTripView(plan: TripPlan(place: SampleContent.places[0], route: nil, isRecording: false))
    }
    .environment(AppRouter())
    .preferredColorScheme(.dark)
}

#Preview("Paused card") {
    ZStack {
        CameraBackdrop()
        TripPausedCard(isRecording: true, onContinue: {}, onExit: {}, onSettings: {}, onCallHelp: {})
            .padding(24)
    }
}
