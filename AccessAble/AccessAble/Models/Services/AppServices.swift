import Foundation
import FirebaseCore

/// Dependency container passed to view models. View models depend on protocols, never concrete services,
/// so each subteam can swap in its implementation without touching anyone else's code.
struct AppServices: Sendable {
    var announcements: any AnnouncementEngineProtocol
    var haptics: any HapticRendering
    var performance: any PerformanceModeProviding
    var scene: any SceneObservationProviding
    var sceneDescriber: any SceneDescribing
    /// Lets trips ask the camera for geo-tracking (AR-2); nil where it can't (the sample scene).
    var geoTracking: (any GeoTrackingProviding)?
    var location: any LocationProvider
    var routing: any RoutingService
    var destinationSearch: any DestinationSearching
    var trip: any TripStateProviding
    var tripActivity: any TripActivityClient
    var locationContext: any LocationContextProviding
    var commands: any CommandInterpreting
    var auth: any AuthService
    var reports: any ReportService = PlaceholderReportService()
    var userProfiles: any UserProfileStore = UnconfiguredUserProfileStore()
    var callSafety: any CallSafetyService = UnavailableCallSettings()
    var volunteerSettings: any VolunteerSettingsStore = UnavailableCallSettings()
    var callerSettings = CallerSettings()
    /// False without REPORT-1's Firebase config; the app then runs without accounts, as before.
    var accountsAvailable = false
    /// True once a real report service is wired (REPORT-3); until then the trip screen offers no reporting.
    var reportsAvailable = false
    var landmarks: any LandmarkObserving = PlaceholderLandmarkProvider()
    // Defaults for lightweight initializers; live() explicitly replaces every call dependency.
    var volunteers: any VolunteerDirectory = PlaceholderVolunteerDirectory()
    var presence: any PresenceService = PlaceholderPresenceService()
    var callSignaling: any CallSignaling = PlaceholderCallSignaling()
    var incomingCalls: any IncomingCallProviding = PlaceholderIncomingCalls()
    var videoCall: any VideoCallSession = PlaceholderVideoCallSession()
    /// Caller–volunteer text chat (CHAT-1); on this phone only without Firebase.
    var chat: any ChatService = PlaceholderChatService()
    /// Starred people (SAVE-1) and past calls (HISTORY-1) for the Call Help tabs.
    var saves: any SavesService = PlaceholderSavesService()
    var callHistory: any CallHistoryProviding = PlaceholderCallHistory()
    /// Profile pictures (PROFILE-2).
    var avatars: any AvatarStore = PlaceholderAvatarStore()
    /// NFC tags on doors, elevators and signs; the placeholder until live() sets the reader.
    var tags: any TagScanning = PlaceholderTagScanner()
    /// The user's Ask AI ranking (T23), read by Ask AI per question. AppViewModel keeps it
    /// in step with the profile.
    var askAISettings = AskAISettings()
    /// What the camera warns about, read by the pipeline every frame. AppViewModel keeps it
    /// in step with the profile.
    var alertSettings = AlertSettings()
    /// Feet or metres for the trip, search and "where am I". AppViewModel keeps it in step with
    /// the profile.
    var distanceSettings = DistanceSettings()
    /// Field-test recording of trips, off until turned on in Developer Tools.
    var tripRecorder = TripRecorder()
    /// The trip in progress, kept for resuming after the app closes; nil where trips aren't kept.
    var savedTrips: SavedTripStore?
    /// The user's route choices, synced with their account where accounts are available.
    var routePreferences = RoutePreferencesStore()
    /// Restarts camera guidance that stops, for the trip and the camera screen alike, so only one of them does.
    let guidanceRecovery = GuidanceRecovery()
    /// Units and phone-aiming help for camera speech (T48). AppViewModel fills it from the
    /// profile's Distance Units and the Phone Aiming Help preference.
    var runtimeSettings = RuntimeSettings()
    /// What an answer the user asked for includes (T50). AppViewModel keeps it in step with
    /// the profile.
    var descriptionSettings = DescriptionSettings()
    /// Auto Repeat for navigation instructions (T49). AppViewModel keeps it in step with the profile.
    var repeatSettings = RepeatSettings()

    /// Real services used by the app. Swap each placeholder as the owning subteam ships.
    @MainActor
    static func live(performance: PerformanceModeMonitor) -> AppServices {
        // One renderer, so the engine's haptics and anyone else's replace each other rather than overlap.
        let haptics = CoreHapticsRenderer()
        let callerSettings = CallerSettings()
        let announcements = AnnouncementEngine(speech: SpeechOutput(), haptics: haptics, callSettings: callerSettings)
        let askAISettings = AskAISettings()
        let alertSettings = AlertSettings()
        let distanceSettings = DistanceSettings()
        let runtimeSettings = RuntimeSettings()
        let descriptionSettings = DescriptionSettings()
        let scene = liveScene(
            performance: performance, announcements: announcements,
            askAISettings: askAISettings, alertSettings: alertSettings,
            runtimeSettings: runtimeSettings,
            descriptionSettings: descriptionSettings
        )
        let trip = PlaceholderTripProvider()        // TODO(Maps 2.2): TripManager / RouteProgressTracker
        let gps = CoreLocationProvider()
        let geoTracking = scene as? any GeoTrackingProviding
        // AR readings only flow while a trip has the camera geo-tracking (AR-2)
        let location = FusedLocationProvider(gps: gps, geoTracking: geoTracking)
        var services = AppServices(
            // The same engine the camera pipeline submits to, so what the UI hears and shows
            // is what CV emitted. A second instance here would receive nothing.
            announcements: announcements,
            haptics: haptics,
            performance: performance,
            scene: scene,
            sceneDescriber: scene,
            location: location,
            // Apple Maps when every Valhalla server fails or is slow; its routes don't know about stairs, so the user is told
            routing: FallbackRoutingService(
                primaries: RoutingConfig.servers.map { ValhallaRoutingService(endpoint: $0) },
                fallback: AppleMapsRoutingService()
            ),
            destinationSearch: DestinationAutocompleter(region: .georgiaTech),
            trip: trip,
            tripActivity: ActivityKitTripActivityClient(),
            // GPS alone: "where am I" is asked outside trips too, where the camera doesn't geo-track
            locationContext: LocationDescriber(location: gps, distances: distanceSettings),
            commands: FoundationModelCommandInterpreter(),
            auth: FirebaseApp.app() != nil ? FirebaseAuthService() : PlaceholderAuthService(signedIn: false),
            callerSettings: callerSettings,
            askAISettings: askAISettings,
            alertSettings: alertSettings,
            distanceSettings: distanceSettings,
            runtimeSettings: runtimeSettings
        )
        let unavailable = UnavailableCallServices(message: "Calls require the shared Firebase configuration on this phone.")
        services.volunteers = unavailable
        services.presence = unavailable
        services.callSignaling = unavailable
        services.incomingCalls = unavailable
        services.geoTracking = geoTracking
        if let analyzer = scene as? ARSceneAnalyzer {
            let perception = analyzer.perception
            services.landmarks = CameraLandmarkProvider(
                scene: analyzer,
                setReadsText: { perception.setReadsLandmarkText($0) },
                // Find and Read speak the signs SignInterpreter knows, so Maps doesn't name them again
                isAnnouncedByCamera: { perception.mode.announcesSigns && SignInterpreter.interpret($0) != nil }
            )
        }
        if FirebaseApp.app() != nil {
            services.reports = FirestoreReportService(auth: services.auth)
            services.reportsAvailable = true
            services.routing = ReportAwareRoutingService(base: services.routing, reports: services.reports)
            services.userProfiles = FirestoreUserProfileStore()
            services.routePreferences = RoutePreferencesStore(sync: FirestoreRoutePreferencesStore())
            services.callSafety = FirestoreCallSafety(auth: services.auth)
            services.volunteerSettings = FirestoreVolunteerSettings(auth: services.auth)
            services.volunteers = FirestoreVolunteerDirectory()
            services.chat = FirestoreChatService(auth: services.auth)
            services.saves = FirestoreSavesService(auth: services.auth)
            services.callHistory = FirestoreCallHistory(auth: services.auth)
            services.avatars = FirestoreAvatarStore(auth: services.auth)
            services.presence = FirestorePresenceService(auth: services.auth, profiles: services.userProfiles)
            services.accountsAvailable = true
            if let tokenURL = LiveKitConfig.callTokenURL {
                services.callSignaling = FirestoreCallSignaling(auth: services.auth, tokenURL: tokenURL)
                services.incomingCalls = FirestoreIncomingCalls(presence: services.presence)
            } else {
                // Without the token Worker nobody can place or accept a call, so a volunteer can't go
                // Online either: they would be rung for calls whose Accept can only fail.
                let unconfigured = UnavailableCallServices(
                    message: CallSignalingError.notConfigured.localizedDescription)
                services.presence = unconfigured
                services.callSignaling = unconfigured
                services.incomingCalls = unconfigured
            }
        }
        services.savedTrips = SavedTripStore()
        services.trip = TripManager(
            location: location, routing: services.routing, announcements: services.announcements,
            reports: services.reportsAvailable ? services.reports : nil,
            landmarks: services.landmarks,
            setTripTracking: { await gps.setTripTracking($0) },
            distances: distanceSettings,
            recorder: services.tripRecorder,
            savedTrips: services.savedTrips,
            battery: BatteryMonitor(battery: DeviceBattery()),
            repeats: services.repeatSettings,
            advanceCueDistance: RouteProgressTracker.advanceDistance
        )

        let analyzer = scene as? ARSceneAnalyzer
        services.videoCall = LiveKitVideoCallSession(
            auth: services.auth,
            pauseCamera: { try analyzer?.pauseForCall() },
            resumeCamera: { try analyzer?.resumeAfterCall($0) }
        )
        services.tags = liveTagScanner()
        return services
    }

    /// The camera pipeline where ARKit world tracking runs; the sample scene elsewhere
    /// (the Simulator, previews).
    @MainActor
    private static func liveScene(
        performance: PerformanceModeMonitor,
        announcements: any AnnouncementSink,
        askAISettings: AskAISettings,
        alertSettings: AlertSettings,
        runtimeSettings: RuntimeSettings,
        descriptionSettings: DescriptionSettings
    ) -> any SceneObservationProviding & SceneDescribing {
        guard ARSessionManager.isSupported else { return PlaceholderSceneProvider() }
        return ARSceneAnalyzer(
            sessionManager: ARSessionManager(),
            perception: ScenePerception(
                alertSettings: alertSettings,
                runtimeSettings: runtimeSettings
            ),
            performance: performance,
            announcements: announcements,
            askAI: AskAI(responder: RuledAskAIResponder(settings: askAISettings, usesMetricUnits: {
                runtimeSettings.usesMetricUnits
            })), // T23 order, T24 rules
            runtimeSettings: runtimeSettings,
            steering: SteeringTones(),
            descriptionSettings: descriptionSettings
        )
    }

    /// How trips open the camera: the trip screen and `TripCameraCoordinator` both go through it.
    var tripCamera: TripCamera {
        TripCamera(scene: scene, geoTracking: geoTracking)
    }

    /// The NFC reader on a device; the sample tag only in the Simulator, where CoreNFC doesn't
    /// exist. A device without a reader (an iPad) keeps the reader, which says it can't scan,
    /// rather than reading out a sample place that isn't there.
    @MainActor
    private static func liveTagScanner() -> any TagScanning {
        // Off: the sample scanner, so nothing opens a scan sheet the build isn't signed for.
        guard FeatureFlags.nfc else { return PlaceholderTagScanner() }
        #if targetEnvironment(simulator)
        return PlaceholderTagScanner()
        #else
        return NFCTagReader()
        #endif
    }

    /// For SwiftUI previews and unit tests.
    @MainActor
    static var preview: AppServices {
        let scene = PlaceholderSceneProvider()
        let callerSettings = CallerSettings()
        // Construct previews directly: never initialize Firebase listeners, LiveKit, GPS or speech.
        var services = AppServices(
            announcements: PlaceholderAnnouncementEngine(callSettings: callerSettings), haptics: PlaceholderHaptics(),
            performance: PerformanceModeMonitor(), scene: scene, sceneDescriber: scene,
            location: PlaceholderLocationProvider(), routing: PlaceholderRoutingService(),
            destinationSearch: PlaceholderDestinationSearch(), trip: PlaceholderTripProvider(),
            tripActivity: PlaceholderTripActivityClient(), locationContext: PlaceholderTripProvider(),
            commands: FoundationModelCommandInterpreter(), auth: PlaceholderAuthService()
        )
        services.distanceSettings = DistanceSettings(units: .metres)
        services.callerSettings = callerSettings
        services.callSafety = PlaceholderCallSafety()
        services.volunteerSettings = PlaceholderVolunteerSettings()
        services.userProfiles = PlaceholderUserProfileStore(profiles: [
            UserProfile(userID: PlaceholderAuthService.sampleUser.id, role: .caller,
                        displayName: "Preview caller", languages: ["English"], createdAt: .now)
        ])
        services.routePreferences = RoutePreferencesStore(
            defaults: UserDefaults(suiteName: "preview-routePreferences") ?? .standard,
            sync: PlaceholderRoutePreferencesSync())
        services.volunteers = PlaceholderVolunteerDirectory()
        services.presence = PlaceholderPresenceService()
        services.videoCall = PlaceholderVideoCallSession()
        services.callSignaling = PlaceholderCallSignaling()
        services.incomingCalls = PlaceholderIncomingCalls()
        // Reports stay in memory, so previews and tests can report a problem.
        services.reports = PlaceholderReportService()
        services.reportsAvailable = true
        return services
    }
}
