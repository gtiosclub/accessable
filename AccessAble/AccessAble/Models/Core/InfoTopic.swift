import Foundation
import Synchronization

// Phase 0 shared contract for announcement preferences (3.3 / task T50).
//
// These two live in Core rather than beside `SettingsPreferences` because
// `AnnouncementEvent` and `GuidanceProfile` both name them: the event says which kind of
// information it carries, and the profile says what the user wants done with that kind.

/// A kind of information the user can prioritize, hear unprompted, or get only when they ask.
///
/// One topic covers several producers — a crowd (T35) and a vehicle approaching (T34) are
/// both `trafficAndCrowds` — so topics are deliberately coarser than
/// `AnnouncementCategory`. They describe what the user is interested in, not how urgent it is.
enum InfoTopic: String, Codable, CaseIterable, Sendable {
    case directions
    case trafficAndCrowds
    case openingsAndObstacles
    case signsAndText
    case partiallyVisibleObjects
    case structureBasics
    case detailedDescription

    var displayName: String {
        switch self {
        case .directions: "Directions"
        case .trafficAndCrowds: "Traffic flow and crowd density"
        case .openingsAndObstacles: "Opening areas and obstacles"
        case .signsAndText: "Locations and styles of recognized signs/texts in view"
        case .partiallyVisibleObjects: "Objects that are partly in view and which way to move to capture them."
        case .structureBasics: "Basic information (size, distance, color) of structures and buildings."
        case .detailedDescription: "Detailed description of view (includes aesthetic appearances)"
        }
    }

    /// Longer explanation, read by VoiceOver as the Settings row's hint.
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

/// How many times the app repeats the latest navigation instruction by itself (T49), before
/// waiting for the user to ask again ("repeat").
enum AutoRepeat: String, Codable, CaseIterable, Sendable {
    case onlyWhenAsked
    /// For as long as the instruction stands, and sooner when the user stops walking.
    /// The saved name is from when it was 10 seconds.
    case everyEightSeconds = "everyTenSeconds"
    case once
    case twice
    case threeTimes

    var displayName: String {
        switch self {
        case .onlyWhenAsked: "Only when I ask"
        case .everyEightSeconds: "Every 8 seconds"
        case .once: "Once"
        case .twice: "Twice"
        case .threeTimes: "Three times"
        }
    }

    /// How many times the instruction is said again after the first time.
    var repeatCount: Int {
        switch self {
        case .onlyWhenAsked: 0
        case .everyEightSeconds: .max
        case .once: 1
        case .twice: 2
        case .threeTimes: 3
        }
    }
}

/// The Auto Repeat choice, read by `TripManager` each time it schedules a repeat (T49).
/// AppViewModel keeps it in step with the profile, so a change in Settings applies to the
/// next instruction.
final class RepeatSettings: Sendable {
    private let state: Mutex<AutoRepeat>

    init(autoRepeat: AutoRepeat = .onlyWhenAsked) {
        state = Mutex(autoRepeat)
    }

    var autoRepeat: AutoRepeat {
        get { state.withLock { $0 } }
        set { state.withLock { $0 = newValue } }
    }
}
