import CoreGraphics
import Foundation
import os

// Stand-in implementations of every protocol in ServiceProtocols.swift.
// They let the app run and SwiftUI previews render before the real services exist.
// Subteams: replace the matching entry in `AppServices.live` when your implementation is ready,
// and keep these around for previews and unit tests.

private let log = Logger(subsystem: "AccessAble", category: "Placeholder")

/// Logs events and republishes them; no priority queue or speech. Replaced by 3.3.
actor PlaceholderAnnouncementEngine: AnnouncementEngineProtocol {
    private nonisolated let delivered = Broadcaster<AnnouncementEvent>()
    private var profile: GuidanceProfile = .default
    private var isPaused = false
    private var last: AnnouncementEvent?

    func submit(_ event: AnnouncementEvent) async {
        guard !isPaused, profile.allows(event), !event.isExpired() else { return }
        log.info("[\(event.category.rawValue)/\(event.priority.rawValue)] \(event.text)")
        last = event
        delivered.send(event)
    }

    nonisolated func deliveredEvents() -> AsyncStream<AnnouncementEvent> {
        delivered.stream(bufferingPolicy: .bufferingNewest(8))
    }

    func repeatLast() async {
        if let last { delivered.send(last) }
    }

    func pause() async { isPaused = true }
    func resume() async { isPaused = false }
    func updateProfile(_ profile: GuidanceProfile) async { self.profile = profile }
}

struct PlaceholderHaptics: HapticRendering {
    func play(_ id: HapticID, intensity: Float) async {
        log.info("haptic \(id.rawValue) @ \(intensity)")
    }
    func stop() async {
        log.info("haptic stop")
    }
}

/// Emits one hard-coded scene so UI work can proceed without a camera.
struct PlaceholderSceneProvider: SceneObservationProviding, SceneDescribing {
    static let sample = SceneObservation(
        detections: [
            Detection(label: "person", confidence: 0.9, boundingBox: CGRect(x: 0.4, y: 0.3, width: 0.2, height: 0.5),
                      distance: 2.0, bearing: .ahead, origin: .model, isHazard: true),
            Detection(label: "chair", confidence: 0.8, boundingBox: CGRect(x: 0.05, y: 0.5, width: 0.2, height: 0.3),
                      distance: 1.0, bearing: RelativeBearing(degrees: -60), origin: .model, isHazard: true),
            Detection(label: "door", confidence: 0.7, boundingBox: CGRect(x: 0.45, y: 0.1, width: 0.15, height: 0.6),
                      distance: 4.0, bearing: .ahead, origin: .mesh, isHazard: false),
        ],
        ground: .sidewalk,
        hasMetricDepth: true
    )

    func observations() -> AsyncStream<SceneObservation> {
        AsyncStream { continuation in
            continuation.yield(Self.sample)
            continuation.finish()
        }
    }

    func start() async throws {}
    func stop() async {}

    func describeCurrentScene() async -> String {
        SceneDescriptionBuilder().describe(Self.sample)
    }

    /// Answers from the sample scene with Ask AI's offline template, so asking about the
    /// camera can be tried in the Simulator.
    func ask(_ question: String, locationContext: String?) async throws -> String {
        var facts = ImageFacts()
        facts.detections = Self.sample.prioritizedDetections
        facts.elevationHazards = Self.sample.elevationHazards
        // The sample scene has no sign, so add one: "where is the exit?" can then be tried here.
        facts.text = Self.sample.recognizedText + [
            RecognizedText(id: UUID(), string: "EXIT", confidence: 0.95, boundingBox: CGRect(x: 0.7, y: 0.1, width: 0.1, height: 0.05), worldPosition: nil)
        ]
        return TemplateAskAIResponder().answer(question, facts: facts)
    }
}

/// Returns a couple of sample tags, spaced out, so the whole scan path — decode, phrase, speak —
/// can be exercised in the Simulator and in previews, where CoreNFC does not exist at all. Two
/// of them, because one press reading several tags is the point of the window.
struct PlaceholderTagScanner: TagScanning {
    var uris = [
        "accessable://place?name=RM.%20342%20Chemistry%20Lab&kind=room",
        "accessable://place?name=ELEVATOR",
    ]
    /// Stands in for the time it takes to move the phone from one plaque to the next.
    var gap: Duration = .seconds(1.2)

    func scans() -> AsyncThrowingStream<String, any Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                for uri in uris {
                    try? await Task.sleep(for: gap)
                    guard !Task.isCancelled else { break }
                    log.info("Placeholder tag scan: \(uri)")
                    continuation.yield(uri)
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

/// Emits one sample fix, heading, and granted permission so UI work can proceed without GPS. Replaced by 2.1.
struct PlaceholderLocationProvider: LocationProvider {
    func locationSamples() -> AsyncStream<LocationSample> {
        AsyncStream { continuation in
            continuation.yield(MapsSamples.location)
            continuation.finish()
        }
    }

    func headingSamples() -> AsyncStream<HeadingSample> {
        AsyncStream { continuation in
            continuation.yield(MapsSamples.heading)
            continuation.finish()
        }
    }

    func authorizationStates() -> AsyncStream<LocationAuthorization> {
        AsyncStream { continuation in
            continuation.yield(.authorized(preciseAccuracy: true))
            continuation.finish()
        }
    }

    func requestAuthorization() async {}
}

/// Returns the sample route for any request, so previews and tests never reach Valhalla.
struct PlaceholderRoutingService: RoutingService {
    func route(
        from origin: GeoCoordinate, to destination: GeoCoordinate, options: RouteOptions
    ) async throws -> NavigationRoute {
        MapsSamples.route
    }
}

/// Hardcoded campus places so previews don't call MapKit.
struct PlaceholderDestinationSearch: DestinationSearching {
    static let samples = [
        SearchSuggestion(title: "Georgia Tech Library", subtitle: "260 Fourth St NW, Atlanta, GA"),
        SearchSuggestion(title: "John Lewis Student Center", subtitle: "351 Ferst Dr NW, Atlanta, GA"),
        SearchSuggestion(title: "Campus Recreation Center", subtitle: "750 Ferst Dr NW, Atlanta, GA"),
    ]

    private let results = Broadcaster<Result<[SearchSuggestion], DestinationSearchError>>()

    func suggestions() -> AsyncStream<Result<[SearchSuggestion], DestinationSearchError>> {
        results.stream()
    }

    func update(query: String) {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        results.send(.success(trimmed.isEmpty ? [] : Self.samples.filter { $0.title.localizedCaseInsensitiveContains(trimmed) }))
    }

    func resolve(_ suggestion: SearchSuggestion) async throws -> Destination {
        Destination(name: suggestion.title, coordinate: MapsSamples.destination.coordinate, address: suggestion.subtitle)
    }
}

struct PlaceholderTripProvider: TripStateProviding, LocationContextProviding {
    func tripStates() -> AsyncStream<TripState> {
        AsyncStream { continuation in
            continuation.yield(.idle)
            continuation.finish()
        }
    }

    func tripRoutes() -> AsyncStream<NavigationRoute?> {
        AsyncStream { $0.finish() }
    }

    func startTrip(route: NavigationRoute, destination: Destination) async {}
    func pauseTrip() async {}
    func resumeTrip() async {}
    func endTrip() async {}

    func currentLocationDescription() async -> String? { nil }
}

/// Publishes one fixed state, so previews can show a trip in progress or arrived.
struct PreviewTripProvider: TripStateProviding {
    let state: TripState

    func tripStates() -> AsyncStream<TripState> {
        AsyncStream { continuation in
            continuation.yield(state)
            continuation.finish()
        }
    }

    func tripRoutes() -> AsyncStream<NavigationRoute?> {
        AsyncStream { $0.finish() }
    }

    func startTrip(route: NavigationRoute, destination: Destination) async {}
    func pauseTrip() async {}
    func resumeTrip() async {}
    func endTrip() async {}
}
