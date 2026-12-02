import MapKit
import SwiftUI

/// Owner: Maps (2.x). Home screen, as in the Figma "Planned Saved" frame: the map of where the
/// user is, Settings and Voice Commands at the top, and Search Destination with the voice
/// assistant's microphone at the bottom. Point to Scan's mute button shows above them while
/// that setting is on.
struct LandingView: View {
    @Environment(AppRouter.self) private var router
    @Environment(AppViewModel.self) private var app
    @Environment(\.scenePhase) private var scenePhase
    @State private var scanModel: PointToScanViewModel?
    @State private var showsCommands = false
    @State private var showsQuickSettings = false
    @State private var tagScan: TagScanViewModel
    private let intents = IntentsModel.shared

    init(services: AppServices? = nil) {
        _tagScan = State(initialValue: TagScanViewModel(services: services))
    }

    var body: some View {
        VStack(spacing: 16) {
            topBar
                .padding(.vertical, 8)
            Spacer()
            if app.preferences.pointToScan {
                muteScanButton
            }
            if FeatureFlags.nfc {
                scanButton
            }
            VoiceAgentCaption()
            bottomBar
        }
        .padding(.horizontal, 24)
        .padding(.bottom, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            CampusMap(accessibilityLabel: "Map of where you are", onOpenPlace: { destination in
                Haptics.play(.selection)
                router.push(.destination(destination))
            })
        }
        .toolbar(.hidden, for: .navigationBar)
        .fullScreenCover(isPresented: $showsCommands) {
            VoiceCommandsSheet()
        }
        .sheet(isPresented: $showsQuickSettings) {
            QuickSettingsSheet(app: app)
        }
        .onAppear {
            ensureScanModel()
            scanModel?.setEnabled(app.preferences.pointToScan)
            scanModel?.setSceneActive(scenePhase == .active)
            scanModel?.setHomeCovered(showsCommands || showsQuickSettings)
            scanModel?.setHomeVisible(true)
        }
        .onDisappear {
            scanModel?.setHomeVisible(false)
        }
        .onChange(of: scenePhase) { _, phase in
            scanModel?.setSceneActive(phase == .active)
        }
        // a full-screen cover doesn't fire onDisappear
        .onChange(of: showsCommands) { _, shown in
            scanModel?.setHomeCovered(shown || showsQuickSettings)
        }
        .onChange(of: showsQuickSettings) { _, shown in
            scanModel?.setHomeCovered(shown || showsCommands)
        }
        .onChange(of: app.preferences.pointToScan) { _, enabled in
            scanModel?.setEnabled(enabled)
        }
        // The Action button or a Siri shortcut can ask for a scan while this screen is the
        // stack's root, whichever screen is on top of it.
        .onChange(of: intents.scanRequested, initial: true) { _, requested in
            guard requested else { return }
            intents.scanRequested = false
            guard FeatureFlags.nfc else { return }
            Task { await tagScan.scan() }
        }
    }

    /// Reads an NFC sticker on a door plaque, an elevator panel or a room number. The hint says
    /// where the antenna is, because that is the part a blind user cannot see.
    private var scanButton: some View {
        VStack(spacing: 6) {
            AgentButton(tagScan.isScanning ? "Reading…" : "Read Tag") {
                Task { await tagScan.scan() }
            }
            .buttonStyle(.pill(.outline))
            .background(.black, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .disabled(tagScan.isScanning)
            // "Read", not "Scan": Home also has Point to scan's "Mute scan".
            .accessibilityLabel("Read a tag")
            .accessibilityHint("Hold the top of your phone against a tagged door, elevator, or sign")

            if let reading = tagScan.lastReading {
                Text(reading)
                    .font(.subheadline)
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.center)
                    .padding(8)
                    .background(.black.opacity(0.8), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    // Already spoken through the announcement engine; VoiceOver reading it
                    // again would say it twice.
                    .accessibilityHidden(true)
            }
        }
    }

    private func ensureScanModel() {
        guard scanModel == nil else { return }
        scanModel = PointToScanViewModel(
            location: app.services.location,
            motion: CoreMotionDeviceMotion(),
            campus: .bundled,
            savedPlaces: { [app] in app.savedPlaces },
            poiProvider: PointToScanPOIProvider(),
            announcements: app.services.announcements,
            distances: { [app] in app.services.distanceSettings.formatter }
        )
    }

    private var muteScanButton: some View {
        let muted = scanModel?.scanMuted ?? false
        return AgentButton(muted ? "Unmute scan" : "Mute scan") {
            scanModel?.toggleMute()
        }
        .buttonStyle(.pill(.outline))
        .background(.black, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    /// Figma "navigation": Settings on the left, Voice Commands (the ear) on the right. Quick
    /// Settings sits 24pt below Settings while it is turned on in Settings.
    private var topBar: some View {
        HStack(alignment: .top) {
            VStack(spacing: 24) {
                CircleIconButton(systemImage: "gearshape", label: "Settings") {
                    router.push(.settings)
                }
                if app.preferences.quickSettingsEnabled {
                    CircleIconButton(systemImage: "slider.horizontal.3", label: "Quick Settings",
                                     hint: "Frequently used preferences") {
                        showsQuickSettings = true
                    }
                }
            }
            Spacer()
            CircleIconButton(systemImage: "ear", label: "Voice commands") {
                Haptics.play(.selection)
                showsCommands = true
            }
        }
    }

    /// Figma: Search Destination with the voice assistant's microphone beside it.
    private var bottomBar: some View {
        HStack(spacing: 16) {
            AgentButton("Search Destination") { router.push(.search) }
                .buttonStyle(.pill(.primary))
            VoiceAgentMicButton()
        }
    }
}

/// Satellite map of campus with the real route, the destination, and the user where they
/// really are. It follows the user, turned so the way they face is up, until they pan the map
/// themselves, and again from the location button; the compass shows where north is whenever
/// it is turned. The arrow points the way
/// the user faces, and is a dot while that isn't known. VoiceOver reads it as one element with
/// `accessibilityLabel`; the spoken directions carry the details.
struct CampusMap: View {
    var routeLine: [CLLocationCoordinate2D]?
    var destination: Destination?
    var accessibilityLabel = "Map"
    /// Shown as warning markers; `accessibilityLabel` should say what they are.
    var reports: [Report] = []
    /// Degrees clockwise from true north the user faces, from the app's own heading; nil goes by the map's compass,
    /// which it gives only while following with heading.
    var facing: Double?
    /// Set on the home screen: tapping a place on the map shows "Category: Name" (Figma), and
    /// tapping that label opens the place.
    var onOpenPlace: ((Destination) -> Void)?
    /// Set before a route is picked: once the route arrives the map frames all of it, with the destination,
    /// instead of following the user. The location button still goes back to following.
    var framesRoute = false
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var selectedPlace: MapFeature?

    /// Shown until a location arrives, and in previews.
    private static let campus = MapCameraPosition.region(MKCoordinateRegion(
        center: CLLocationCoordinate2D(latitude: 33.7756, longitude: -84.3963),
        latitudinalMeters: 1200,
        longitudinalMeters: 1200
    ))

    @State private var position = MapCameraPosition.userLocation(followsHeading: true, fallback: campus)
    /// Degrees clockwise from north that the map is turned, so the arrow can be turned back to where the user faces.
    @State private var mapHeading: Double = 0
    /// Ticks every second while the marker rests on MapKit's compass reading, so an old reading turns back
    /// into a dot. Not a TimelineView: MapKit can render annotations off the main thread, where that view's
    /// main-actor content closure traps under Swift 6.
    @State private var clock = Date.now

    var body: some View {
        Map(position: $position, selection: $selectedPlace) {
            if let selectedPlace, onOpenPlace != nil {
                Annotation(selectedPlace.title ?? "Place", coordinate: selectedPlace.coordinate, anchor: .top) {
                    placeLabel(selectedPlace)
                }
                .annotationTitles(.hidden)
            }
            if let routeLine {
                // a dark casing keeps the white line visible over roofs, roads and grass alike
                MapPolyline(coordinates: routeLine)
                    .stroke(.black, style: routeStroke(width: routeWidth + 4))
                MapPolyline(coordinates: routeLine)
                    .stroke(.white, style: routeStroke(width: routeWidth))
            }
            if let destination {
                Marker(destination.name, systemImage: "flag.checkered", coordinate: destination.coordinate.clCoordinate)
            }
            // black on yellow, the warning colours, stands out over any imagery
            ForEach(reports) { report in
                Annotation(report.kind.title, coordinate: report.coordinate.clCoordinate, anchor: .center) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.title2)
                        .foregroundStyle(.black)
                        .padding(9)
                        .background(.yellow, in: Circle())
                        .overlay(Circle().stroke(.black, lineWidth: 2))
                        // much larger and it would hide the route it marks
                        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                        .accessibilityHidden(true)
                }
            }
            // The real location, so it moves with each fix (and with a simulated GPX walk).
            UserAnnotation { user in
                userMarker(heading: user.heading)
            }
        }
        .mapStyle(.imagery(elevation: .flat))
        .mapFeatureSelectionDisabled { _ in onOpenPlace == nil }
        .mapControls {
            MapCompass()
            // following stops when the user pans; this brings it back
            MapUserLocationButton()
        }
        .onChange(of: routeLine?.count, initial: true) {
            guard framesRoute, let routeLine, !routeLine.isEmpty else { return }
            let points = routeLine + (destination.map { [$0.coordinate.clCoordinate] } ?? [])
            withAnimation { position = .rect(.fitting(points)) }
        }
        .onMapCameraChange(frequency: .continuous) { context in
            mapHeading = context.camera.heading
        }
        .task(id: facing == nil) {
            guard facing == nil else { return }
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                clock = .now
            }
        }
        .ignoresSafeArea()
        // On the home screen VoiceOver can reach the map's places and the label; elsewhere it's one element.
        .accessibilityElement(children: onOpenPlace == nil ? .ignore : .contain)
        .accessibilityLabel(accessibilityLabel)
    }

    /// Figma "description of selected": a black rounded label under the place.
    private func placeLabel(_ feature: MapFeature) -> some View {
        let name = feature.title ?? "Place"
        let category = feature.pointOfInterestCategory.map(Self.categoryName)
        let text = category.map { "\($0): \(name)" } ?? name
        return Button {
            selectedPlace = nil
            onOpenPlace?(Destination(
                name: name,
                coordinate: GeoCoordinate(latitude: feature.coordinate.latitude, longitude: feature.coordinate.longitude)
            ))
        } label: {
            Text(text)
                .font(.body)
                .foregroundStyle(.white)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: 200, alignment: .leading)
                .padding(10)
                .background(.black, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(.plain)
        .padding(.top, 8)
        .accessibilityLabel(text)
        .accessibilityHint("Opens this place")
        .agentButton(text, hint: "place picked on the map; opens it") {
            selectedPlace = nil
            onOpenPlace?(Destination(
                name: name,
                coordinate: GeoCoordinate(latitude: feature.coordinate.latitude, longitude: feature.coordinate.longitude)
            ))
        }
    }

    /// "MKPOICategoryPublicTransport" → "Public Transport".
    static func categoryName(_ category: MKPointOfInterestCategory) -> String {
        let raw = category.rawValue.replacingOccurrences(of: "MKPOICategory", with: "")
        return raw.reduce(into: "") { text, letter in
            if letter.isUppercase, !text.isEmpty { text.append(" ") }
            text.append(letter)
        }
    }

    /// An arrow the way the user faces, turned back by however far the map is turned, or a dot while neither `facing`
    /// nor the compass has said: an arrow fixed to the screen would point the wrong way once the user pans. Redrawn
    /// every second while it rests on MapKit's reading, since nothing else redraws it once that reading stops coming.
    @ViewBuilder
    private func userMarker(heading: CLHeading?) -> some View {
        if let facing {
            marker(facing: facing)
        } else {
            marker(facing: heading.flatMap {
                Self.fallbackFacing(trueHeading: $0.trueHeading, magneticHeading: $0.magneticHeading,
                                    accuracy: $0.headingAccuracy, timestamp: $0.timestamp, now: clock)
            })
        }
    }

    private func marker(facing: Double?) -> some View {
        Image(systemName: facing == nil ? "circle.fill" : "location.north.fill")
            .font(.title)
            .foregroundStyle(Color(red: 0.2, green: 0.2, blue: 0.75))
            .padding(18)
            .rotationEffect(.degrees((facing ?? mapHeading) - mapHeading))
            .background(.white.opacity(0.7), in: Circle())
    }

    /// MapKit's compass reading in degrees clockwise from north, true north when known, held to the trip's own rules:
    /// nil when invalid, rougher than the compass is trusted, or old. MapKit stops sending headings once its camera
    /// stops following, and an old one would leave an arrow frozen pointing one way.
    static func fallbackFacing(trueHeading: Double, magneticHeading: Double, accuracy: Double,
                               timestamp: Date, now: Date) -> Double? {
        guard accuracy >= 0, accuracy <= HeadingEstimator.maximumCompassError,
              now.timeIntervalSince(timestamp) <= HeadingEstimator.maximumSampleAge else { return nil }
        return trueHeading >= 0 ? trueHeading : magneticHeading
    }

    /// Points; thicker when Increase Contrast is on.
    private var routeWidth: CGFloat { contrast == .increased ? 10 : 7 }

    private func routeStroke(width: CGFloat) -> StrokeStyle {
        StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round)
    }
}

#Preview {
    NavigationStack {
        LandingView()
    }
    .environment(AppRouter())
    .environment(AppViewModel.preview)
    .preferredColorScheme(.dark)
}
