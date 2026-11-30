import CoreLocation
import Foundation

// Placeholder content for the redesigned screens. Swap these for real services
// (search, recorded routes, volunteers, chat) when the backend is ready.

enum PlaceCategory: String, Codable, CaseIterable, Hashable, Sendable {
    case restaurants
    case labeledPlaces
    case parks
    case publicTransit

    var displayName: String {
        switch self {
        case .restaurants: "Restaurants"
        case .labeledPlaces: "Labeled Places"
        case .parks: "Parks"
        case .publicTransit: "Public Transit"
        }
    }

    /// Added to the search so a chip finds that kind of place near campus.
    var searchTerm: String {
        switch self {
        case .restaurants: "restaurants"
        case .labeledPlaces: "buildings"
        case .parks: "parks"
        case .publicTransit: "transit"
        }
    }

    /// "Restaurant: Sunset Grill" on the landing map.
    var singularName: String {
        switch self {
        case .restaurants: "Restaurant"
        case .labeledPlaces: "Building"
        case .parks: "Park"
        case .publicTransit: "Transit"
        }
    }
}

struct SamplePlace: Identifiable, Hashable, Sendable {
    let id: String
    var name: String
    var address: String
    var category: PlaceCategory
    var rating: Double
    var reviewCount: Int
    var recordedRouteCount: Int
    var isSaved: Bool
    var isRecent: Bool
    var latitude: Double
    var longitude: Double
    var label: String? = nil

    var displayName: String {
        guard let label, !label.isEmpty else { return name }
        return label
    }

    var coordinate: CLLocationCoordinate2D { CLLocationCoordinate2D(latitude: latitude, longitude: longitude) }
}

extension SamplePlace {
    /// A real place from search, for the route and trip screens that still take a
    /// `SamplePlace`. Keeps the name, coordinate and address; it has no ratings or recorded
    /// routes.
    init(destination: Destination) {
        self.init(
            id: "destination:\(destination.coordinate.latitude),\(destination.coordinate.longitude)",
            name: destination.name,
            address: destination.address ?? "",
            category: .labeledPlaces,
            rating: 0,
            reviewCount: 0,
            recordedRouteCount: 0,
            isSaved: false,
            isRecent: false,
            latitude: destination.coordinate.latitude,
            longitude: destination.coordinate.longitude
        )
    }
}

struct SampleRouteStep: Hashable, Sendable {
    var text: String
    var details: [String] = []
}

struct SampleRoute: Identifiable, Hashable, Sendable {
    let id: String
    var title: String
    var minutes: Int
    var isRecorded: Bool
    var steps: [SampleRouteStep]
    /// Short facts shown as tags after the time, e.g. "More Stairs", "Flat Road".
    var tags: [String] = []
}

enum RoutePlanMode: Hashable, Sendable {
    case recorded
    case new
}

struct TripPlan: Hashable, Sendable {
    var place: SamplePlace
    var route: SampleRoute?
    /// Recording a new route while walking it.
    var isRecording: Bool
    /// The starting point picked in search; nil for My Location. A live trip still starts
    /// where the user is, and says so.
    var origin: SamplePlace? = nil
    /// The real route picked before the trip; nil asks for one when the trip starts.
    var plannedRoute: PlannedRoute? = nil
}

// `Volunteer` now lives in Models/Calls/Volunteer.swift.

// `ChatMessage` now lives in Models/Calls/Chat.swift.

struct TripAnnouncement: Identifiable, Hashable, Sendable {
    enum Kind: Hashable, Sendable {
        /// Obstacles and hazards; shown red.
        case warning
        /// Directions and descriptions; shown cyan.
        case info
    }

    let id: UUID
    var text: String
    var kind: Kind

    init(id: UUID = UUID(), text: String, kind: Kind) {
        self.id = id
        self.text = text
        self.kind = kind
    }
}

/// Voice commands that the Voice Commands page lists. Basics work from the landing page's
/// microphone; Navigation commands (and Call Help) work during a trip and can be tried there
/// by tapping them.
enum VoiceCommandHint: String, CaseIterable, Identifiable, Sendable {
    case openSettings
    case goToDestination
    case savedDestinations
    case callHelp
    case describeSurroundings
    case describeLocation
    case pauseTrip
    case resumeTrip
    case repeatWarning
    case reportProblem

    enum Section: String, CaseIterable, Identifiable, Sendable {
        case basics = "Basics"
        case navigation = "Navigation"

        var id: Self { self }

        /// Where the section's commands are heard.
        var context: String {
            switch self {
            case .basics: "On the home screen"
            case .navigation: "During a trip"
            }
        }
    }

    var id: Self { self }

    var section: Section {
        switch self {
        case .openSettings, .goToDestination, .savedDestinations, .callHelp: .basics
        case .describeSurroundings, .describeLocation, .pauseTrip, .resumeTrip, .repeatWarning, .reportProblem: .navigation
        }
    }

    /// Ways to say it, shown as “one” / “another”.
    var phrases: [String] {
        switch self {
        case .openSettings: ["Open settings"]
        case .goToDestination: ["Go to [destination]"]
        case .savedDestinations: ["Saved destinations"]
        case .callHelp: ["Call help"]
        case .describeSurroundings: ["Describe my surroundings"]
        case .describeLocation: ["Describe my location", "Where am I?"]
        case .pauseTrip: ["Pause this trip", "Pause Trip"]
        case .resumeTrip: ["Resume this trip", "Resume Trip"]
        case .repeatWarning: ["Repeat warning"]
        case .reportProblem: ["Report construction"]
        }
    }

    var phrase: String { phrases[0] }

    var summary: String {
        switch self {
        case .openSettings: "Opens Settings."
        case .goToDestination: "Opens the place if it's found, otherwise Search Destination."
        case .savedDestinations: "Opens Search Destination with your saved locations."
        case .callHelp: "Starts a video call with an available volunteer."
        case .describeSurroundings: "Lists what the camera sees around you."
        case .describeLocation: "Tells you the street you're on and what's nearby."
        case .pauseTrip: "Pauses directions until you continue."
        case .resumeTrip: "Continues a paused trip."
        case .repeatWarning: "Says the last obstacle warning again."
        case .reportProblem: "Reports a problem where you are. Also say report blocked path, report closed entrance, report elevator, or report other."
        }
    }

    /// Whether the trip screen can run it when tapped.
    var canTryOnTrip: Bool {
        section == .navigation || self == .callHelp
    }

    /// What the trip screen shows when the command is tried.
    var sampleResponse: TripAnnouncement? {
        switch self {
        case .repeatWarning: TripAnnouncement(text: SampleContent.pillarWarning, kind: .warning)
        case .describeSurroundings: TripAnnouncement(text: "Lamp post; Open area; Concrete floor; 10 floor building", kind: .info)
        case .describeLocation: TripAnnouncement(text: "Longman Road, next to restaurant Koko Bar, convenient store", kind: .info)
        case .openSettings, .goToDestination, .savedDestinations, .callHelp, .pauseTrip, .resumeTrip, .reportProblem: nil
        }
    }
}

enum SampleContent {
    static let pillarWarning = "Stop and move left; pillar in front"

    static let places: [SamplePlace] = [
        SamplePlace(id: "north-ave", name: "North Avenue Dining Hall", address: "120 North Ave NW, Atlanta, GA 30313",
                    category: .restaurants, rating: 4.0, reviewCount: 19, recordedRouteCount: 1,
                    isSaved: false, isRecent: false, latitude: 33.7712, longitude: -84.3916),
        SamplePlace(id: "eastside", name: "Eastside Garden Café", address: "455 Spring St NW, Atlanta, GA 30308",
                    category: .restaurants, rating: 4.5, reviewCount: 45, recordedRouteCount: 0,
                    isSaved: false, isRecent: false, latitude: 33.7745, longitude: -84.3890),
        SamplePlace(id: "brittain", name: "Brittain Dining Hall", address: "355 Ferst Dr NW, Atlanta, GA 30332",
                    category: .restaurants, rating: 4.0, reviewCount: 31, recordedRouteCount: 2,
                    isSaved: false, isRecent: false, latitude: 33.7727, longitude: -84.3912),
        SamplePlace(id: "culc", name: "Clough Undergraduate Learning Commons", address: "266 4th St NW, Atlanta, GA 30313",
                    category: .labeledPlaces, rating: 4.0, reviewCount: 19, recordedRouteCount: 1,
                    isSaved: false, isRecent: false, latitude: 33.7749, longitude: -84.3964),
        SamplePlace(id: "culc-152", name: "CULC Room 152", address: "266 4th St NW, Room 152, Atlanta, GA 30313",
                    category: .labeledPlaces, rating: 4.5, reviewCount: 45, recordedRouteCount: 1,
                    isSaved: false, isRecent: false, latitude: 33.7748, longitude: -84.3962),
        SamplePlace(id: "kaldis", name: "Kaldi's Café", address: "266 4th St NW, Atlanta, GA 30313",
                    category: .restaurants, rating: 4.5, reviewCount: 45, recordedRouteCount: 0,
                    isSaved: false, isRecent: false, latitude: 33.7750, longitude: -84.3966),
        SamplePlace(id: "maple", name: "Maple Street Dining", address: "88 Maple St NW, Atlanta, GA 30313",
                    category: .restaurants, rating: 4.0, reviewCount: 42, recordedRouteCount: 0,
                    isSaved: false, isRecent: false, latitude: 33.7790, longitude: -84.3990),
        SamplePlace(id: "maple-west", name: "Maple Street Dining West", address: "102 Maple St NW, Atlanta, GA 30313",
                    category: .restaurants, rating: 4.0, reviewCount: 42, recordedRouteCount: 0,
                    isSaved: false, isRecent: false, latitude: 33.7792, longitude: -84.4001),
        SamplePlace(id: "sunset", name: "Sunset Grill", address: "730 Peachtree St NE, Atlanta, GA 30308",
                    category: .restaurants, rating: 4.5, reviewCount: 88, recordedRouteCount: 0,
                    isSaved: false, isRecent: false, latitude: 33.7760, longitude: -84.3850),
        SamplePlace(id: "tech-green", name: "Tech Green", address: "Tech Green, Atlanta, GA 30332",
                    category: .parks, rating: 4.5, reviewCount: 120, recordedRouteCount: 0,
                    isSaved: false, isRecent: false, latitude: 33.7743, longitude: -84.3975),
        SamplePlace(id: "na-station", name: "North Avenue Station", address: "713 W Peachtree St NE, Atlanta, GA 30308",
                    category: .publicTransit, rating: 3.5, reviewCount: 64, recordedRouteCount: 1,
                    isSaved: false, isRecent: false, latitude: 33.7716, longitude: -84.3870),
    ]

    static var savedPlaces: [SamplePlace] { places.filter(\.isSaved) }
    static var recentPlaces: [SamplePlace] { places.filter(\.isRecent) }

    /// Places whose name or address contains `query`, optionally limited to one category.
    static func search(_ query: String, category: PlaceCategory?) -> [SamplePlace] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty || category != nil else { return [] }
        return places.filter { place in
            let matchesQuery = trimmed.isEmpty
                || place.name.localizedStandardContains(trimmed)
                || place.address.localizedStandardContains(trimmed)
                || initials(of: place.name).localizedStandardContains(trimmed)
            let matchesCategory = category.map { place.category == $0 } ?? true
            return matchesQuery && matchesCategory
        }
    }

    /// "Clough Undergraduate Learning Commons" → "CULC", so short names find the building.
    private static func initials(of name: String) -> String {
        String(name.split(separator: " ").compactMap(\.first))
    }

    static let walkSteps: [SampleRouteStep] = [
        SampleRouteStep(text: "Exit the building."),
        SampleRouteStep(text: "Turn left."),
        SampleRouteStep(text: "Walk 50 ft past one intersection."),
        SampleRouteStep(text: "Wait for the bus; scan route number."),
        SampleRouteStep(text: "Board the bus and exit at North Ave."),
    ]

    static func routes(to place: SamplePlace, mode: RoutePlanMode) -> [SampleRoute] {
        switch mode {
        case .recorded:
            return (0..<max(place.recordedRouteCount, 1)).map { index in
                SampleRoute(
                    id: "\(place.id)-recorded-\(index)",
                    title: index == 0 ? "Route with more stairs" : "Route with fewer crossings",
                    minutes: 16 + index * 4,
                    isRecorded: true,
                    steps: walkSteps,
                    tags: [index == 0 ? "More Stairs" : "Fewer Crossings", "Recorded Route"]
                )
            }
        case .new:
            return [
                SampleRoute(id: "\(place.id)-fastest", title: "Fastest Route", minutes: 16, isRecorded: false,
                            steps: walkSteps, tags: ["Fastest", "More Stairs"]),
                SampleRoute(id: "\(place.id)-accessible", title: "Step-Free Route", minutes: 20, isRecorded: false,
                            steps: walkSteps, tags: ["Longer", "Flat Road", "Recommended"]),
                SampleRoute(id: "\(place.id)-longer", title: "Longer Route", minutes: 24, isRecorded: false,
                            steps: walkSteps, tags: ["Longest", "Fewer Crossings"]),
            ]
        }
    }

    static let activeVolunteers: [Volunteer] = [
        Volunteer(id: "shruthi", name: "Shruthi", availableUntil: "Until 4 PM", isOnline: true),
        Volunteer(id: "anaika", name: "Anaika", availableUntil: "Until 4 PM", isOnline: true),
    ]

    static let savedVolunteers: [Volunteer] = activeVolunteers

    static let recentVolunteers: [Volunteer] = [
        Volunteer(id: "catherine", name: "Catherine", availableUntil: "Until 4 PM", isOnline: true),
        Volunteer(id: "mahati", name: "Mahati", availableUntil: "Until 4 PM", isOnline: true),
    ]
}
