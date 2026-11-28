import MapKit
import SwiftUI

/// Owner: Maps (2.x). Home screen: Settings, Dev Tools and Voice commands at the top, Search
/// Destination at the bottom, over a plain background for now (a static image is to come).
///
/// There is no camera or map here, so no camera/map switch either: the camera runs on the
/// trip screen, where the switch is, and from Dev Tools.
struct LandingView: View {
    @Environment(AppRouter.self) private var router
    @State private var showsCommands = false
    @State private var tagScan: TagScanViewModel
    private let intents = IntentsModel.shared

    init(services: AppServices? = nil) {
        _tagScan = State(initialValue: TagScanViewModel(services: services))
    }

    var body: some View {
        VStack(spacing: 12) {
            topBar
            Spacer()
            scanButton
            searchButton
        }
        .padding(.horizontal, 24)
        .padding(.bottom, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.navy.ignoresSafeArea())
        .toolbar(.hidden, for: .navigationBar)
        .sheet(isPresented: $showsCommands) {
            VoiceCommandsSheet()
        }
        // The Action button or a Siri shortcut can ask for a scan while this screen is the
        // stack's root, whichever screen is on top of it.
        .onChange(of: intents.scanRequested, initial: true) { _, requested in
            guard requested else { return }
            intents.scanRequested = false
            Task { await tagScan.scan() }
        }
    }

    private var topBar: some View {
        HStack {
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
            .accessibilityLabel("Developer tools")
            .accessibilityHint("Computer vision, maps, haptics, and command features")
            Spacer()
            CircleIconButton(systemImage: "info", label: "Voice commands") {
                showsCommands = true
            }
        }
    }

    /// Reads an NFC sticker on a door plaque, an elevator panel or a room number. The hint says
    /// where the antenna is, because that is the part a blind user cannot see.
    private var scanButton: some View {
        VStack(spacing: 6) {
            Button {
                Task { await tagScan.scan() }
            } label: {
                Label(tagScan.isScanning ? "Scanning…" : "Scan Tag", systemImage: "wave.3.right")
            }
            .buttonStyle(.pill(.outline))
            .disabled(tagScan.isScanning)
            .accessibilityLabel("Scan a tag")
            .accessibilityHint("Hold the top of your phone against a tagged door, elevator, or sign")

            if let reading = tagScan.lastReading {
                Text(reading)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    // Already spoken through the announcement engine; VoiceOver reading it
                    // again would say it twice.
                    .accessibilityHidden(true)
            }
        }
    }

    private var searchButton: some View {
        Button("Search Destination") { router.push(.search) }
            .buttonStyle(.pill(.primary))
    }
}

/// Satellite map of campus with the sample places marked.
struct CampusMap: View {
    var routeLine: [CLLocationCoordinate2D]?

    var body: some View {
        Map(initialPosition: .region(MKCoordinateRegion(
            center: CLLocationCoordinate2D(latitude: SampleContent.campusLatitude, longitude: SampleContent.campusLongitude),
            latitudinalMeters: 1200,
            longitudinalMeters: 1200
        ))) {
            ForEach(SampleContent.places) { place in
                Marker(place.name, coordinate: place.coordinate)
            }
            if let routeLine, let current = routeLine.first {
                MapPolyline(coordinates: routeLine)
                    .stroke(.white, lineWidth: 6)
                Annotation("You", coordinate: current) {
                    Image(systemName: "location.north.fill")
                        .font(.title)
                        .foregroundStyle(Color(red: 0.2, green: 0.2, blue: 0.75))
                        .padding(18)
                        .background(.white.opacity(0.7), in: Circle())
                }
            }
        }
        .mapStyle(.imagery(elevation: .flat))
        .ignoresSafeArea()
    }
}

#Preview {
    NavigationStack {
        LandingView()
    }
    .environment(AppRouter())
    .preferredColorScheme(.dark)
}
