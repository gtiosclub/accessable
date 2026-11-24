import Foundation

/// How many times an unprompted announcement repeats before it waits for the user to ask again.
enum AutoRepeat: String, Codable, CaseIterable, Sendable {
    case onlyWhenAsked
    case once
    case twice
    case threeTimes

    var displayName: String {
        switch self {
        case .onlyWhenAsked: "Only when I ask"
        case .once: "Once"
        case .twice: "Twice"
        case .threeTimes: "Three times"
        }
    }
}

/// A kind of information the user can prioritize, hear unprompted, or get only when they ask.
enum InfoTopic: String, Codable, CaseIterable, Sendable {
    case directions
    case trafficAndCrowds
    case openingsAndObstacles
    case signsAndText
    case partiallyVisibleObjects
    case structureBasics
    case detailedDescription

    /// Short name shown on the Settings page.
    var displayName: String {
        switch self {
        case .directions: "Directions"
        case .trafficAndCrowds: "Traffic flow and crowd density"
        case .openingsAndObstacles: "Opening areas and obstacles"
        case .signsAndText: "Recognized signs/texts in view"
        case .partiallyVisibleObjects: "Objects partly in view"
        case .structureBasics: "Structures and buildings"
        case .detailedDescription: "Detailed description of view"
        }
    }

    /// Longer explanation, read by VoiceOver as the row's hint.
    var detail: String {
        switch self {
        case .directions: "Turns and distances along the route."
        case .trafficAndCrowds: "How busy the street and sidewalk are."
        case .openingsAndObstacles: "Open space ahead and anything in the way."
        case .signsAndText: "Where recognized signs and text are, and how they look."
        case .partiallyVisibleObjects: "Objects that are partly in view, and which way to move to capture them."
        case .structureBasics: "Basic information, like size, distance and color, about structures and buildings."
        case .detailedDescription: "A detailed description of the view, including how it looks."
        }
    }
}

/// Settings-page preferences that are not part of `GuidanceProfile`.
/// Saved by `AppViewModel`; the announcement pipeline does not read them yet.
struct SettingsPreferences: Codable, Hashable, Sendable {
    var phoneAimingHelp: Bool
    var usesMetricUnits: Bool
    /// Also give walking time with distances in directions.
    var usesTimeForDistance: Bool
    var autoRepeat: AutoRepeat
    /// Information that goes first when several things could be announced.
    var prioritizedTopics: Set<InfoTopic>
    /// Information announced without the user asking.
    var unpromptedTopics: Set<InfoTopic>
    /// Information given when the user asks.
    var promptedTopics: Set<InfoTopic>
    var usesSystemScreenReader: Bool
    var quickSettingsEnabled: Bool
    /// Show an explanation under each choice on the Settings page.
    var includesSettingsDescriptions: Bool

    /// Defaults for a new user. Metric follows the device's region.
    static var `default`: SettingsPreferences {
        SettingsPreferences(
            phoneAimingHelp: true,
            usesMetricUnits: Locale.current.measurementSystem == .metric,
            usesTimeForDistance: true,
            autoRepeat: .onlyWhenAsked,
            prioritizedTopics: [.detailedDescription, .trafficAndCrowds],
            unpromptedTopics: [.directions, .trafficAndCrowds, .openingsAndObstacles],
            promptedTopics: [.trafficAndCrowds, .signsAndText, .partiallyVisibleObjects, .structureBasics],
            usesSystemScreenReader: true,
            quickSettingsEnabled: true,
            includesSettingsDescriptions: false
        )
    }
}

extension SettingsPreferences {
    /// Settings saved before a field existed decode with that field's default
    /// instead of failing and losing everything else.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = SettingsPreferences.default
        phoneAimingHelp = try c.decodeIfPresent(Bool.self, forKey: .phoneAimingHelp) ?? d.phoneAimingHelp
        usesMetricUnits = try c.decodeIfPresent(Bool.self, forKey: .usesMetricUnits) ?? d.usesMetricUnits
        usesTimeForDistance = try c.decodeIfPresent(Bool.self, forKey: .usesTimeForDistance) ?? d.usesTimeForDistance
        autoRepeat = try c.decodeIfPresent(AutoRepeat.self, forKey: .autoRepeat) ?? d.autoRepeat
        prioritizedTopics = try c.decodeIfPresent(Set<InfoTopic>.self, forKey: .prioritizedTopics) ?? d.prioritizedTopics
        unpromptedTopics = try c.decodeIfPresent(Set<InfoTopic>.self, forKey: .unpromptedTopics) ?? d.unpromptedTopics
        promptedTopics = try c.decodeIfPresent(Set<InfoTopic>.self, forKey: .promptedTopics) ?? d.promptedTopics
        usesSystemScreenReader = try c.decodeIfPresent(Bool.self, forKey: .usesSystemScreenReader) ?? d.usesSystemScreenReader
        quickSettingsEnabled = try c.decodeIfPresent(Bool.self, forKey: .quickSettingsEnabled) ?? d.quickSettingsEnabled
        includesSettingsDescriptions = try c.decodeIfPresent(Bool.self, forKey: .includesSettingsDescriptions)
            ?? d.includesSettingsDescriptions
    }
}
