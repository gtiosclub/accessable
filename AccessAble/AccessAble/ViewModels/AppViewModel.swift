import Foundation
import Observation
import Synchronization
import UIKit

/// App-wide state: the user's GuidanceProfile, onboarding status, performance mode, and the service container.
/// Injected into the view hierarchy with `.environment(appViewModel)`.
@MainActor
@Observable
final class AppViewModel {
    var profile: GuidanceProfile {
        didSet {
            save(profile, forKey: Keys.profile)
            let profile = profile
            services.askAISettings.priorities = profile.aiPriorities
            services.alertSettings.filter = profile.alertFilter
            services.alertSettings.soundCues = profile.channels.contains(.spatialAudio)
            services.distanceSettings.units = profile.distanceUnits
            // Camera speech follows the same Distance Units as trips and search (T48).
            services.runtimeSettings.usesMetricUnits = profile.distanceUnits.system() == .metric
            services.runtimeSettings.guidanceProfile = profile
            Self.applyHaptics(profile)
            services.descriptionSettings.profile = profile
            services.repeatSettings.autoRepeat = profile.autoRepeat
            Task { await services.announcements.updateProfile(profile) }
        }
    }

    /// Settings-page choices that are not part of the GuidanceProfile.
    var preferences: SettingsPreferences {
        didSet {
            save(preferences, forKey: Keys.preferences)
            services.runtimeSettings.phoneAimingHelp = preferences.phoneAimingHelp
            phoneAimingHelpFlag.set(preferences.phoneAimingHelp)
        }
    }

    /// Kept separately so older GuidanceProfile and SettingsPreferences data still decode.
    var callerPreferences: CallerPreferences {
        get { services.callerSettings.preferences }
        set {
            services.callerSettings.preferences = newValue
            save(newValue.normalized, forKey: Keys.callerPreferences)
        }
    }

    var hasCompletedOnboarding: Bool {
        didSet { defaults.set(hasCompletedOnboarding, forKey: Keys.onboarded) }
    }

    let performance: PerformanceModeMonitor
    let services: AppServices
    let savedPlacesStore: SavedPlacesStore
    let recentPlacesStore: RecentPlacesStore

    var savedPlaces: [SavedPlace] { savedPlacesStore.places }
    var recentPlaces: [RecentPlace] { recentPlacesStore.places }

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var tripCameraTask: Task<Void, Never>?
    @ObservationIgnored private var tripActivityTask: Task<Void, Never>?
    @ObservationIgnored private let foregrounds: AsyncStream<Void>.Continuation
    /// Readable off the main actor by the trip camera's AR-5 hold-up prompt.
    @ObservationIgnored private let phoneAimingHelpFlag = PhoneAimingHelpFlag(true)
    /// So `preferences.usesSystemScreenReader` keeps matching the OS instead of freezing at
    /// whatever onboarding last recorded (task T51).
    @ObservationIgnored private var voiceOverObserver: NSObjectProtocol?

    private enum Keys {
        static let profile = "guidanceProfile"
        static let onboarded = "hasCompletedOnboarding"
        static let preferences = "settingsPreferences"
        static let callerPreferences = "callerPreferences.v1"
        static let savedPlaces = "savedPlaces"
        static let recentPlaces = "recentPlaces"
    }

    init(defaults: UserDefaults = .standard, services: AppServices? = nil) {
        self.defaults = defaults
        let performance = PerformanceModeMonitor()
        self.performance = performance
        self.services = services ?? .live(performance: performance)
        self.savedPlacesStore = SavedPlacesStore(defaults: defaults, storageKey: Keys.savedPlaces)
        self.recentPlacesStore = RecentPlacesStore(defaults: defaults, storageKey: Keys.recentPlaces)
        self.profile = Self.loadProfile(from: defaults)
        self.preferences = Self.load(SettingsPreferences.self, forKey: Keys.preferences, from: defaults) ?? .default
        self.hasCompletedOnboarding = defaults.bool(forKey: Keys.onboarded)
        let (foregroundStream, foregrounds) = AsyncStream<Void>.makeStream()
        self.foregrounds = foregrounds
        self.services.callerSettings.preferences = Self.load(CallerPreferences.self, forKey: Keys.callerPreferences, from: defaults) ?? CallerPreferences()
        self.services.runtimeSettings.phoneAimingHelp = self.preferences.phoneAimingHelp

        let profile = self.profile
        self.services.askAISettings.priorities = profile.aiPriorities
        self.services.alertSettings.filter = profile.alertFilter
        self.services.alertSettings.soundCues = profile.channels.contains(.spatialAudio)
        self.services.distanceSettings.units = profile.distanceUnits
        self.services.runtimeSettings.usesMetricUnits = profile.distanceUnits.system() == .metric
        self.services.runtimeSettings.guidanceProfile = profile
        Self.applyHaptics(profile)
        self.services.descriptionSettings.profile = profile
        self.services.repeatSettings.autoRepeat = profile.autoRepeat
        let announcements = self.services.announcements
        Task { await announcements.updateProfile(profile) }

        phoneAimingHelpFlag.set(preferences.phoneAimingHelp)
        let aimingFlag = phoneAimingHelpFlag
        var tripCamera = TripCameraCoordinator(
            trip: self.services.trip, camera: self.services.tripCamera,
            recovery: self.services.guidanceRecovery, announcements: announcements,
            phoneAimingHelp: { aimingFlag.get() }
        )
        let runtimeSettings = self.services.runtimeSettings
        tripCamera.routeSide = { runtimeSettings.routeSide = $0 }
        tripCameraTask = Task { await tripCamera.run() }
        let tripActivity = TripActivityController(
            trip: self.services.trip, activity: self.services.tripActivity, distances: self.services.distanceSettings,
            foregrounds: foregroundStream
        )
        tripActivityTask = Task { await tripActivity.run() }
        observeVoiceOverStatus()
    }

    isolated deinit {
        if let voiceOverObserver { NotificationCenter.default.removeObserver(voiceOverObserver) }
    }

    /// A trip's Live Activity can only start in the foreground, so one that failed in the background starts now.
    func appBecameActive() {
        foregrounds.yield()
    }

    func completeOnboarding(with profile: GuidanceProfile) {
        self.profile = profile
        // Live system truth replaces onboarding's one-time self-report the moment onboarding
        // finishes; observeVoiceOverStatus() keeps it accurate for the rest of the app's life.
        preferences.usesSystemScreenReader = UIAccessibility.isVoiceOverRunning
        hasCompletedOnboarding = true
    }

    /// Tap and app-feedback haptics follow the same Haptics switch and strength as guidance.
    private static func applyHaptics(_ profile: GuidanceProfile) {
        Haptics.isEnabled = profile.channels.contains(.haptics)
        Haptics.intensity = profile.hapticIntensity
    }

    /// Keeps `preferences.usesSystemScreenReader` live instead of frozen at onboarding time
    /// (task T51): VoiceOver can be turned on or off from iOS Settings at any point while
    /// AccessAble is running, and the app should notice without needing a relaunch.
    private func observeVoiceOverStatus() {
        // VoiceOver may have been switched while the app wasn't running.
        preferences.usesSystemScreenReader = UIAccessibility.isVoiceOverRunning
        voiceOverObserver = NotificationCenter.default.addObserver(
            forName: UIAccessibility.voiceOverStatusDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.preferences.usesSystemScreenReader = UIAccessibility.isVoiceOverRunning
            }
        }
    }

    // MARK: - Persistence

    private func save<T: Encodable>(_ value: T, forKey key: String) {
        if let data = try? JSONEncoder().encode(value) {
            defaults.set(data, forKey: key)
        }
    }

    /// T50 moved the topic lists and Auto Repeat from the preferences to the profile. A profile
    /// saved before that takes the user's choices from the saved preferences, once; saving it
    /// afterwards records them in the profile.
    private static func loadProfile(from defaults: UserDefaults) -> GuidanceProfile {
        guard let profile = load(GuidanceProfile.self, forKey: Keys.profile, from: defaults) else { return .default }
        guard let data = defaults.data(forKey: Keys.profile),
              let saved = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              saved["prioritizedTopics"] == nil,
              let legacy = load(LegacyAnnouncementPreferences.self, forKey: Keys.preferences, from: defaults)
        else { return profile }
        return legacy.applied(to: profile)
    }

    private static func load<T: Decodable>(_ type: T.Type, forKey key: String, from defaults: UserDefaults) -> T? {
        guard let data = defaults.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }
}

extension AppViewModel {
    /// In-memory, already-onboarded instance for SwiftUI previews.
    static var preview: AppViewModel {
        let vm = AppViewModel(defaults: UserDefaults(suiteName: "preview") ?? .standard, services: .preview)
        vm.hasCompletedOnboarding = true
        return vm
    }
}

/// Settings → Phone Aiming Help, readable off the main actor by the trip camera.
private final class PhoneAimingHelpFlag: Sendable {
    private let value: Mutex<Bool>
    init(_ initial: Bool) { value = Mutex(initial) }
    func get() -> Bool { value.withLock { $0 } }
    func set(_ next: Bool) { value.withLock { $0 = next } }
}
