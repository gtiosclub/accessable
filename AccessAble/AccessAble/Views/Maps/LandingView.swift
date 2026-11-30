import MapKit
import SwiftUI

/// The landing page: the campus map, Settings and Voice Commands at the top, and
/// Search Destination with the microphone at the bottom. Tapping a place on the map shows
/// what it is; tapping that label opens the place.
struct LandingView: View {
    @Environment(AppRouter.self) private var router
    @State private var showsCommands = false
    @State private var selectedPlaceID: SamplePlace.ID?
    @State private var voice = LandingVoiceCommands()

    var body: some View {
        VStack(spacing: 0) {
            topBar
                .padding(.horizontal, 24)
                .padding(.vertical, 8)
            Spacer()
            if let heard = voice.heard {
                Text(heard.isEmpty ? "Listening…" : heard)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.white)
                    .lineLimit(2)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(.black.opacity(0.8), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .padding(.horizontal, 24)
                    .accessibilityHidden(true)
                    .transition(.opacity)
            }
            bottomBar
                .padding(24)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            CampusMap(selection: $selectedPlaceID, onOpenPlace: { place in
                Haptics.play(.selection)
                router.push(.place(place))
            })
        }
        .animation(.easeInOut(duration: 0.2), value: voice.heard)
        .toolbar(.hidden, for: .navigationBar)
        .fullScreenCover(isPresented: $showsCommands) {
            VoiceCommandsSheet()
        }
        .onAppear {
            voice.onRoute = { router.push($0) }
            voice.onShowCommands = { showsCommands = true }
        }
        .onDisappear { voice.cancel() }
    }

    private var topBar: some View {
        HStack(alignment: .top) {
            CircleIconButton(systemImage: "gearshape", label: "Settings") {
                router.push(.settings)
            }
            Spacer()
            Button {
                router.push(.developerTools)
            } label: {
                Label("Dev Tools", systemImage: "hammer.fill")
            }
            .buttonStyle(.pill(.outline, size: .compact))
            .background(.black.opacity(0.6), in: Capsule())
            .padding(.top, 11)
            .accessibilityLabel("Developer tools")
            .accessibilityHint("Computer vision, maps, haptics, and command features")
            .agentButton("Developer tools") { router.push(.developerTools) }
            Spacer()
            CircleIconButton(systemImage: "ear", label: "Voice commands") {
                Haptics.play(.selection)
                showsCommands = true
            }
        }
    }

    private var bottomBar: some View {
        HStack(spacing: 16) {
            AgentButton("Search Destination") { router.push(.search) }
                .buttonStyle(.pill(.primary))
            MicButton(isMuted: !voice.isListening, hint: "Say a command, like Open settings or Go to North Avenue Dining Hall") {
                Haptics.play(.selection)
                Task { await voice.toggle() }
            }
        }
    }
}

/// The landing page microphone: listens for one of the Basics voice commands and opens it.
@MainActor
@Observable
final class LandingVoiceCommands {
    /// What has been heard so far while listening; nil when not listening.
    private(set) var heard: String?
    var isListening: Bool { dictation.isRecording }

    @ObservationIgnored var onRoute: ((AppRoute) -> Void)?
    @ObservationIgnored var onShowCommands: (() -> Void)?
    @ObservationIgnored private let dictation = SpeechDictation()
    @ObservationIgnored private var silenceTask: Task<Void, Never>?

    func toggle() async {
        if dictation.isRecording {
            dictation.stop()
            return
        }
        heard = ""
        dictation.onTranscript = { [weak self] text, isFinal in self?.didHear(text, isFinal: isFinal) }
        dictation.onError = { [weak self] message in
            self?.heard = nil
            AccessibilityNotification.Announcement(message).post()
        }
        await dictation.start()
        if dictation.isRecording { armSilenceTimer() } else { heard = nil }
    }

    func cancel() {
        silenceTask?.cancel()
        dictation.cancel()
        heard = nil
    }

    private func didHear(_ text: String, isFinal: Bool) {
        heard = text
        guard isFinal else {
            armSilenceTimer()
            return
        }
        silenceTask?.cancel()
        heard = nil
        handle(text)
    }

    private func armSilenceTimer() {
        silenceTask?.cancel()
        silenceTask = Task { [weak self] in
            try? await Task.sleep(for: TripSessionViewModel.silenceTimeout)
            guard !Task.isCancelled else { return }
            self?.dictation.stop()
        }
    }

    private func handle(_ text: String) {
        guard let command = Self.command(for: text) else {
            AccessibilityNotification.Announcement("Try Open settings, Go to a place, Saved destinations, or Call help.").post()
            return
        }
        switch command {
        case .route(let route): onRoute?(route)
        case .showCommands: onShowCommands?()
        }
    }

    enum Command: Equatable {
        case route(AppRoute)
        case showCommands
    }

    /// The Basics commands. "Go to …" opens the place when one matches, otherwise search.
    static func command(for text: String) -> Command? {
        let lowered = text.lowercased()
        if TripSessionViewModel.asksForHelp(lowered) { return .route(.callHelp) }
        if lowered.contains("setting") { return .route(.settings) }
        if lowered.contains("command") || lowered.contains("what can i say") { return .showCommands }
        if lowered.contains("saved") || lowered.contains("search") { return .route(.search) }
        for lead in ["go to ", "take me to ", "navigate to ", "directions to "] {
            guard let range = lowered.range(of: lead) else { continue }
            let name = text[range.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
            if let place = SampleContent.search(name, category: nil).first {
                return .route(.place(place))
            }
            return .route(.search)
        }
        return nil
    }
}

/// Satellite map of campus with the sample places marked.
///
/// - Landing page: pass `selection` to show a label for the tapped place ("Restaurant:
///   Sunset Grill"); tapping the label calls `onOpenPlace`.
/// - Trip map: pass `routeLine` for the white route and the "you" arrow at its start, and
///   `destination` for the place's label.
struct CampusMap: View {
    var routeLine: [CLLocationCoordinate2D]?
    var destination: SamplePlace?
    var selection: Binding<SamplePlace.ID?>?
    var onOpenPlace: ((SamplePlace) -> Void)?

    var body: some View {
        Map(initialPosition: .region(MKCoordinateRegion(
            center: CLLocationCoordinate2D(latitude: SampleContent.campusLatitude, longitude: SampleContent.campusLongitude),
            latitudinalMeters: 1200,
            longitudinalMeters: 1200
        )), selection: selection ?? .constant(nil)) {
            ForEach(SampleContent.places) { place in
                Marker(place.name, coordinate: place.coordinate)
                    .tag(place.id)
            }
            if let selected {
                Annotation(selected.name, coordinate: selected.coordinate, anchor: .top) {
                    selectedLabel(selected)
                }
                .annotationTitles(.hidden)
            }
            if let routeLine, let current = routeLine.first {
                MapPolyline(coordinates: routeLine)
                    .stroke(.white, lineWidth: 6)
                if let destination {
                    Annotation(destination.name, coordinate: destination.coordinate, anchor: .bottom) {
                        Text(destination.name)
                            .font(.title3.bold())
                            .foregroundStyle(.white)
                            .padding(10)
                            .background(Theme.darkGreyLabel, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                            .padding(.bottom, 44)
                    }
                    .annotationTitles(.hidden)
                }
                Annotation("You", coordinate: current) {
                    Image(systemName: "arrowtriangle.up.fill")
                        .font(.system(size: 50, weight: .bold))
                        .foregroundStyle(Theme.userArrow)
                        .frame(width: 69, height: 69)
                        .padding(10)
                        .background(.white.opacity(0.78), in: Circle())
                }
            } else {
                UserAnnotation {
                    Image("UserMarker")
                }
            }
        }
        .mapStyle(.imagery(elevation: .flat))
        .ignoresSafeArea()
    }

    private var selected: SamplePlace? {
        guard let id = selection?.wrappedValue else { return nil }
        return SampleContent.places.first { $0.id == id }
    }

    private func selectedLabel(_ place: SamplePlace) -> some View {
        Button {
            onOpenPlace?(place)
        } label: {
            Text("\(place.category.singularName): \(place.name)")
                .font(.body)
                .foregroundStyle(.white)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: 200, alignment: .leading)
                .padding(10)
                .background(.black, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(.plain)
        .padding(.top, 8)
        .accessibilityHint("Opens this place")
    }
}

#Preview {
    NavigationStack {
        LandingView()
    }
    .environment(AppRouter())
    .preferredColorScheme(.dark)
}
