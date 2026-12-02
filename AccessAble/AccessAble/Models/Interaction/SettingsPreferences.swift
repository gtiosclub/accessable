import Foundation
import Synchronization

/// Settings-page preferences that are not part of `GuidanceProfile`.
///
/// What the announcement pipeline reads lives in `GuidanceProfile`, which the engine is
/// already given through `updateProfile`: the topic lists and the repeat limit moved there
/// for T50. What is left here is read by the UI.
struct SettingsPreferences: Codable, Hashable, Sendable {
    var phoneAimingHelp: Bool
    var usesMetricUnits: Bool
    /// Also give walking time with distances in directions.
    var usesTimeForDistance: Bool
    var usesSystemScreenReader: Bool
    var quickSettingsEnabled: Bool
    /// Names nearby places while the user holds the phone flat on the home screen and turns.
    var pointToScan: Bool
    /// Show an explanation under each choice on the Settings page.
    var includesSettingsDescriptions: Bool

    /// Defaults for a new user. Metric follows the device's region.
    static var `default`: SettingsPreferences {
        SettingsPreferences(
            phoneAimingHelp: true,
            usesMetricUnits: Locale.current.measurementSystem == .metric,
            usesTimeForDistance: true,
            usesSystemScreenReader: true,
            quickSettingsEnabled: true,
            pointToScan: false,
            includesSettingsDescriptions: false
        )
    }
}

// Settings saved before a field existed still load, with that field's default.
extension SettingsPreferences {
    private enum CodingKeys: String, CodingKey {
        case phoneAimingHelp, usesMetricUnits, usesTimeForDistance, usesSystemScreenReader, quickSettingsEnabled, pointToScan
        case includesSettingsDescriptions
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            phoneAimingHelp: try container.decodeIfPresent(Bool.self, forKey: .phoneAimingHelp) ?? true,
            usesMetricUnits: try container.decodeIfPresent(Bool.self, forKey: .usesMetricUnits)
                ?? (Locale.current.measurementSystem == .metric),
            usesTimeForDistance: try container.decodeIfPresent(Bool.self, forKey: .usesTimeForDistance) ?? true,
            usesSystemScreenReader: try container.decodeIfPresent(Bool.self, forKey: .usesSystemScreenReader) ?? true,
            quickSettingsEnabled: try container.decodeIfPresent(Bool.self, forKey: .quickSettingsEnabled) ?? true,
            pointToScan: try container.decodeIfPresent(Bool.self, forKey: .pointToScan) ?? false,
            includesSettingsDescriptions: try container.decodeIfPresent(Bool.self, forKey: .includesSettingsDescriptions) ?? false
        )
    }
}

/// The topic lists and repeat setting as they were saved in `SettingsPreferences` before T50
/// moved them to `GuidanceProfile`. Read once, to carry a user's choices over to the profile.
struct LegacyAnnouncementPreferences: Decodable {
    var autoRepeat: AutoRepeat?
    var prioritizedTopics: Set<InfoTopic>?
    var unpromptedTopics: Set<InfoTopic>?
    var promptedTopics: Set<InfoTopic>?

    /// The choices carried over into `profile`, where it doesn't have its own yet.
    func applied(to profile: GuidanceProfile) -> GuidanceProfile {
        var profile = profile
        if let autoRepeat { profile.autoRepeat = autoRepeat }
        if let prioritizedTopics { profile.prioritizedTopics = prioritizedTopics }
        if let unpromptedTopics { profile.unpromptedTopics = unpromptedTopics }
        if let promptedTopics { profile.promptedTopics = promptedTopics }
        return profile
    }
}

/// Settings the running app reads while the user changes preferences.
final class RuntimeSettings: Sendable {
    private struct State: Sendable {
        var phoneAimingHelp = true
        var usesMetricUnits = true
        var routeSide: TurnSide?
        var guidanceProfile: GuidanceProfile?
    }
    
    private let state = Mutex(State())
    
    var phoneAimingHelp: Bool {
        get { state.withLock { $0.phoneAimingHelp } }
        set { state.withLock { $0.phoneAimingHelp = newValue }}
    }
    
    var usesMetricUnits: Bool {
        get { state.withLock { $0.usesMetricUnits } }
        set { state.withLock { $0.usesMetricUnits = newValue } }
    }

    /// The side of Maps' next turn while a trip is walked and the turn is near; nil otherwise.
    /// The camera goes round obstacles on this side when it is free, so the user is already
    /// on the side they need for the turn. Set by `TripCameraCoordinator`.
    var routeSide: TurnSide? {
        get { state.withLock { $0.routeSide } }
        set { state.withLock { $0.routeSide = newValue } }
    }

    /// The same profile the announcement engine has, so the camera knows before counting a
    /// warning as said whether the engine will speak it at all (`GuidanceProfile.allows`).
    var guidanceProfile: GuidanceProfile? {
        get { state.withLock { $0.guidanceProfile } }
        set { state.withLock { $0.guidanceProfile = newValue } }
    }
}
