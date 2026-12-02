import CoreLocation
import Foundation

struct LocationSample: Codable, Equatable, Sendable {
    var coordinate: GeoCoordinate
    /// Radius of uncertainty in metres.
    var horizontalAccuracy: Double
    var timestamp: Date
    /// Metres per second. `nil` when Core Location has no valid value, never 0, so a missing reading can't pass for
    /// standing still.
    var speed: Double? = nil
    /// Metres per second. `nil` when unknown; the simulator often reports none, so don't require it to use `speed`.
    var speedAccuracy: Double? = nil
    /// Direction of travel (not where the phone points) in degrees clockwise from true north, 0..<360. `nil` when
    /// Core Location has no valid value, such as while standing still, never 0, so a missing reading can't pass for
    /// due north.
    var course: Double? = nil
    /// Degrees. `nil` when unknown; the simulator often reports none, so don't require it to use `course`.
    var courseAccuracy: Double? = nil
    /// Where the reading came from (AR-3).
    var source: LocationSource = .gps
}

enum LocationSource: String, Codable, Sendable {
    case gps
    /// ARKit geo-tracking, matching what the camera sees to Apple's street imagery.
    case ar
}

extension LocationSample {
    /// Fails when the fix itself is invalid.
    init?(_ location: CLLocation) {
        guard location.horizontalAccuracy >= 0 else { return nil }
        self.init(
            coordinate: GeoCoordinate(location.coordinate),
            horizontalAccuracy: location.horizontalAccuracy,
            timestamp: location.timestamp,
            speed: validReading(location.speed),
            speedAccuracy: validReading(location.speedAccuracy),
            course: validReading(location.course),
            courseAccuracy: validReading(location.courseAccuracy)
        )
    }
}

/// Where the top of the phone points, from the compass; or, from AR, where the back camera faces.
struct HeadingSample: Equatable, Sendable {
    /// Degrees clockwise from true north, 0..<360. `nil` when true north is unavailable.
    var trueHeading: Double?
    /// Degrees clockwise from magnetic north, 0..<360.
    var magneticHeading: Double
    /// Maximum deviation in degrees.
    var accuracy: Double
    var timestamp: Date
    /// Where the reading came from (AR-4).
    var source: HeadingSource = .compass
}

enum HeadingSource: String, Sendable {
    case compass
    /// The way the camera faces, from ARKit geo-tracking. True north only, so `magneticHeading` repeats it.
    case ar
}

extension HeadingSample {
    /// Fails when the reading is invalid.
    init?(_ heading: CLHeading) {
        guard heading.headingAccuracy >= 0 else { return nil }
        self.init(
            trueHeading: validReading(heading.trueHeading),
            magneticHeading: heading.magneticHeading,
            accuracy: heading.headingAccuracy,
            timestamp: heading.timestamp
        )
    }
}

/// Core Location reports an invalid reading as a negative value.
private func validReading(_ value: Double) -> Double? {
    value >= 0 ? value : nil
}

enum LocationAuthorization: Equatable, Sendable {
    case notDetermined
    case restricted
    case denied
    /// `preciseAccuracy` is false when the user turned off Precise Location.
    case authorized(preciseAccuracy: Bool)
}

extension LocationAuthorization {
    init(status: CLAuthorizationStatus, accuracy: CLAccuracyAuthorization) {
        switch status {
        case .notDetermined:
            self = .notDetermined
        case .restricted:
            self = .restricted
        case .denied:
            self = .denied
        case .authorizedWhenInUse, .authorizedAlways:
            self = .authorized(preciseAccuracy: accuracy == .fullAccuracy)
        @unknown default:
            // Safest reading of a status we don't know yet: don't proceed as if location works.
            self = .denied
        }
    }
}

struct Destination: Codable, Hashable, Sendable {
    var name: String
    var coordinate: GeoCoordinate
    var address: String? = nil
}

struct SearchSuggestion: Identifiable, Equatable, Sendable {
    let title: String
    let subtitle: String
    var coordinate: GeoCoordinate? = nil

    var id: String { "\(title)\n\(subtitle)" }
}

enum DestinationSearchError: Error, Equatable, Sendable {
    case noMatch
    case suggestionsUnavailable
}

/// A route found before the trip, handed on so the trip walks that exact route.
struct PlannedRoute: Hashable, Sendable {
    var destination: Destination
    var route: NavigationRoute
    /// When it was requested, so the trip can tell if it is too old to start on.
    var requestedAt: Date
    /// The preferences the route was found with, which the trip's reroutes keep to.
    var preferences = RoutePreferences()
    /// Other routes found with `route`, for the route picker; empty once one is picked.
    var alternatives: [NavigationRoute] = []
    /// For a saved trip being resumed, the step of `route` that was next; nil for a trip from the route's start.
    var resumingAtStep: Int? = nil
}

struct RouteOptions: Equatable, Sendable {
    /// Metres per second, greater than 0. Valhalla takes km/h, so its client converts.
    var walkingSpeed: Double = 1.2
    var excludeLocations: [GeoCoordinate] = []
    var excludePolygons: [[GeoCoordinate]] = []
    /// Reports to route around besides those `ReportAwareRoutingService` fetches, such as one that just appeared on
    /// the route ahead. Only that service reads them; a plain routing service ignores them.
    var reports: [Report] = []
    /// How many other routes `RoutingService.routes` may add after the best one, for the route picker. Fewer, or
    /// none, may come back; `route` ignores it.
    var alternates = 0

    // Valhalla pedestrian costing preferences. Nil, NaN, or infinite leaves Valhalla's default; Valhalla's client
    // clamps the rest to the ranges noted.
    /// Seconds added for each flight of steps, 0–43200.
    var stepPenalty: Double?
    /// Seconds added for each elevator, 0–43200.
    var elevatorPenalty: Double?
    /// 0 avoids hills, 1 doesn't mind them.
    var useHills: Double?
    /// 0 doesn't mind unlit ways, 1 prefers lit ones.
    var useLit: Double?
    /// Multiplier on the cost of walkways, 0.1–100000.
    var walkwayFactor: Double?
    /// Multiplier on the cost of sidewalks, 0.1–100000.
    var sidewalkFactor: Double?
    /// Multiplier on the cost of alleys, 0.1–100000.
    var alleyFactor: Double?
    /// Multiplier on the cost of driveways, 0.1–100000.
    var drivewayFactor: Double?
    /// Seconds added for entering a service road, 0–43200.
    var servicePenalty: Double?
    /// Multiplier on the cost of service roads, 0.1–100000.
    var serviceFactor: Double?
    /// 0 avoids tracks, 1 prefers them.
    var useTracks: Double?
    /// Hardest SAC hiking scale path allowed, 0–6.
    var maxHikingDifficulty: Int?
}

enum RoutingError: Error, Equatable, Sendable {
    case noRouteFound
    case serverUnavailable
    /// HTTP 429 or 402: the routing service is out of credits or throttling us.
    case usageLimitReached
    /// HTTP 401/403 from Stadia: the app's API key is missing, revoked, or rotated. Not fixable by the user.
    case notAuthorized
    /// Valhalla refused the exclusions themselves: too many points, or too long a polygon perimeter.
    case exclusionsRejected
    /// The request could not be built or was rejected, or the response could not be decoded or failed
    /// `NavigationRoute` validation.
    case invalidResponse
}

struct RouteStep: Codable, Hashable, Sendable {
    var kind: ManeuverKind
    /// Index into `NavigationRoute.coordinates` where this maneuver begins.
    var coordinateIndex: Int
    /// Display text from the routing engine.
    var instruction: String
    /// Text for speech.
    var spokenInstruction: String
    /// `spokenInstruction` also announces the following step, as in "Turn right. Then Continue.".
    var announcesNextStep: Bool = false
    /// The routing engine named no street or path for where this step goes, so its instruction says only which way.
    /// Only Valhalla says so; false means named or not known.
    var isUnnamed: Bool = false
}

extension RouteStep {
    // In an extension so the memberwise init keeps its default; routes saved before the flag existed still decode.
    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        kind = try container.decode(ManeuverKind.self, forKey: .kind)
        coordinateIndex = try container.decode(Int.self, forKey: .coordinateIndex)
        instruction = try container.decode(String.self, forKey: .instruction)
        spokenInstruction = try container.decode(String.self, forKey: .spokenInstruction)
        announcesNextStep = try container.decodeIfPresent(Bool.self, forKey: .announcesNextStep) ?? false
        isUnnamed = try container.decodeIfPresent(Bool.self, forKey: .isUnnamed) ?? false
    }

    /// The instruction with ", toward <building>" ending its first sentence, which is this step's own: "Turn left.
    /// Then continue." becomes "Turn left, toward Clough. Then continue." (#375).
    func spokenInstruction(toward building: String) -> String {
        let end = spokenInstruction.firstIndex(of: ".") ?? spokenInstruction.endIndex
        return spokenInstruction[..<end] + ", toward \(building)" + spokenInstruction[end...]
    }

    /// "stairs going up" or "stairs going down" when the instruction text says which way, otherwise "stairs". Only
    /// wording about the stairs themselves counts: a wrong direction is worse than none, and "down" can be a street.
    var stairsPhrase: String {
        let text = (instruction + " " + spokenInstruction).lowercased()
            .split(whereSeparator: { !$0.isLetter }).joined(separator: " ")
        let padded = " \(text) "
        func says(_ phrases: [String]) -> Bool { phrases.contains { padded.contains(" \($0) ") } }
        if says(["stairs up", "up the stairs", "upstairs", "steps up", "up the steps"]) { return "stairs going up" }
        if says(["stairs down", "down the stairs", "downstairs", "steps down", "down the steps"]) {
            return "stairs going down"
        }
        return "stairs"
    }

    /// Valhalla capitalizes the step it joins on, "Turn left. Then Turn right.", which reads oddly on screen.
    static func withLowercaseThen(_ text: String) -> String {
        text.replacing(/\. Then (\p{Lu})/) { ". Then " + $0.output.1.lowercased() }
    }

    /// The instruction without the compass direction Valhalla starts a route with, which a blind user can't act on:
    /// "Walk north on Ferst Drive." becomes "Follow Ferst Drive.", and "Walk north for 50 meters." becomes "Follow the
    /// path for 50 meters.". Any other instruction is returned as it is.
    static func withoutCompassDirection(_ text: String) -> String {
        // Valhalla's start phrases, "Head <direction>", "Walk <direction>" and the like, in its eight directions
        let start = /(?i)(?:head|walk|drive|bike|go)\s+(?:(?:north|south)(?:east|west)?|east|west)\b/
        guard let match = text.prefixMatch(of: start) else { return text }
        let rest = text[match.range.upperBound...]
        if let street = rest.prefixMatch(of: /\s+on\s+/) {
            return "Follow " + rest[street.range.upperBound...]
        }
        // only where the direction ends the phrase, so "Walk North Avenue." is a street, not a direction
        guard rest.isEmpty || rest.prefixMatch(of: /[.,;]|\s+(?:for|to|toward)\s/) != nil else { return text }
        return "Follow the path" + rest
    }
}

enum RouteSource: String, Codable, Sendable {
    /// Valhalla, which knows about stairs, kerbs and step-free paths.
    case valhalla
    /// Apple Maps, the backup when Valhalla fails or is slow. It knows nothing of stairs or crossings.
    case appleMaps

    /// Said when the user is given an Apple Maps route.
    static let backupNotice = "Using backup directions. They may include stairs, and crossings may not be announced."
}

/// Always valid: created and decoded only through the validating init, which derives the distances.
struct NavigationRoute: Codable, Hashable, Sendable {
    let coordinates: [GeoCoordinate]
    let steps: [RouteStep]
    /// Seconds.
    let estimatedDuration: Double
    /// Metres from the start to each coordinate. Same count as `coordinates`; starts at 0.
    let cumulativeDistances: [Double]
    /// Active reports this route passes because it couldn't avoid them. Not encoded: reports name their reporter.
    var unavoidedReports: [Report] = []
    /// Active reports near this route that it goes around. Not encoded: reports name their reporter.
    var avoidedReports: [Report] = []
    /// Which service found the route, for telling the user about a backup route. Not encoded: only the trip it was
    /// found for announces it.
    var source: RouteSource = .valhalla

    enum ValidationError: Error, Equatable, Sendable {
        case tooFewCoordinates
        case invalidCoordinate(index: Int)
        case missingArrival
        case stepIndexOutOfRange(stepIndex: Int)
        case stepsOutOfOrder(stepIndex: Int)
        case invalidDuration
    }

    init(coordinates: [GeoCoordinate], steps: [RouteStep], estimatedDuration: Double) throws(ValidationError) {
        guard coordinates.count >= 2 else { throw .tooFewCoordinates }
        // Range checks also reject NaN and infinity.
        if let index = coordinates.firstIndex(where: {
            !(-90.0...90.0).contains($0.latitude) || !(-180.0...180.0).contains($0.longitude)
        }) {
            throw .invalidCoordinate(index: index)
        }
        guard steps.last?.kind == .arrive else { throw .missingArrival }
        guard estimatedDuration.isFinite, estimatedDuration >= 0 else { throw .invalidDuration }
        for (index, step) in steps.enumerated() {
            guard coordinates.indices.contains(step.coordinateIndex) else {
                throw .stepIndexOutOfRange(stepIndex: index)
            }
            if index > 0, step.coordinateIndex < steps[index - 1].coordinateIndex {
                throw .stepsOutOfOrder(stepIndex: index)
            }
        }

        self.coordinates = coordinates
        self.steps = steps
        self.estimatedDuration = estimatedDuration
        self.cumulativeDistances = GeoMath.cumulativeDistances(along: coordinates)
    }

    /// Metres.
    var totalDistance: Double { cumulativeDistances[cumulativeDistances.count - 1] }

    // Only the inputs are encoded; decoding re-runs validation and re-derives the distances.
    private enum CodingKeys: String, CodingKey {
        case coordinates
        case steps
        case estimatedDuration
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let coordinates = try container.decode([GeoCoordinate].self, forKey: .coordinates)
        let steps = try container.decode([RouteStep].self, forKey: .steps)
        let estimatedDuration = try container.decode(Double.self, forKey: .estimatedDuration)
        do {
            try self.init(coordinates: coordinates, steps: steps, estimatedDuration: estimatedDuration)
        } catch {
            throw DecodingError.dataCorrupted(DecodingError.Context(
                codingPath: decoder.codingPath,
                debugDescription: "Invalid NavigationRoute: \(error)",
                underlyingError: error
            ))
        }
    }
}

/// Where a point falls on a `NavigationRoute`.
struct RouteProjection: Equatable, Sendable {
    /// The GPS coordinate that was projected, unchanged. Snap, clamp, and vertex rounding only affect `coordinate`.
    let originalCoordinate: GeoCoordinate
    /// Closest point on the route.
    let coordinate: GeoCoordinate
    /// The segment holding `coordinate`, from `coordinates[segmentIndex]` to `coordinates[segmentIndex + 1]`.
    let segmentIndex: Int
    /// Metres from the route start to `coordinate`.
    let distanceAlongRoute: Double
    /// Metres from `coordinate` to the original point: negative left of the direction of travel, positive right.
    let sideOffset: Double
}

extension NavigationRoute {
    /// Closest point on the route to `point`, exact on `GeoMath`'s sphere.
    ///
    /// - `segments` restricts the search to those segment indices; it defaults to the whole route. It must be
    ///   non-empty and within `0..<coordinates.count - 1`, or this traps.
    /// - Before the start or past the end of the searched segments, the projection clamps to the endpoint.
    /// - When the foot (where the point lands on the route) is within about 1 mm of a vertex, the projection is that
    ///   vertex: `distanceAlongRoute` equals its `cumulativeDistances` entry exactly, and `sideOffset` is the distance
    ///   to it.
    /// - `abs(sideOffset)` equals `GeoMath.distance(from: point, to: coordinate)` exactly, signed by the side of the
    ///   chosen segment's great circle the point is on, even when clamped. A segment under about 1 mm long counts
    ///   as its start point and has no side, so its offset is never negative.
    /// - Treat the sign as unreliable when `sideOffset` is tiny or the foot is a vertex: at a corner it comes from
    ///   whichever segment won.
    /// - Only exactly equal distances (identical geometry) tie, and resolve to the lowest index; near-ties go to
    ///   whichever segment rounding favours.
    /// - Past the end of a route whose last segment is under about 1 mm, `distanceAlongRoute` can fall up to 1 mm
    ///   short of `totalDistance`, so compare arrival with a tolerance.
    /// - `originalCoordinate` is always `point`, including after snap, clamp, and vertex rounding.
    /// - A NaN or infinite point gives NaN `distanceAlongRoute` and `sideOffset`, `originalCoordinate` and
    ///   `coordinate` equal to the point, and `segmentIndex` equal to the first searched segment; check `isFinite`
    ///   before using the result.
    func projection(of point: GeoCoordinate, segments: Range<Int>? = nil) -> RouteProjection {
        GeoMath.project(point, onto: coordinates, cumulativeDistances: cumulativeDistances,
                        segments: segments ?? 0..<coordinates.count - 1)
    }
}

/// Fixtures for previews, placeholder services, and tests.
enum MapsSamples {
    static let origin = GeoCoordinate(latitude: 33.775, longitude: -84.399)
    static let destination = Destination(
        name: "Sample entrance",
        coordinate: GeoCoordinate(latitude: 33.776, longitude: -84.399),
        address: "Sample campus walkway"
    )
    static let location = LocationSample(
        coordinate: origin,
        horizontalAccuracy: 5,
        timestamp: Date(timeIntervalSince1970: 1_700_000_000),
        speed: 1.25,
        speedAccuracy: 0.5,
        course: 0,
        courseAccuracy: 15
    )
    static let heading = HeadingSample(
        trueHeading: 0,
        magneticHeading: 5,
        accuracy: 10,
        timestamp: Date(timeIntervalSince1970: 1_700_000_000)
    )
    // Static, known-good data, so validation cannot fail.
    static let route = try! NavigationRoute(
        coordinates: [origin, destination.coordinate],
        steps: [
            RouteStep(kind: .depart, coordinateIndex: 0, instruction: "Head north",
                      spokenInstruction: "Continue north along the walkway."),
            RouteStep(kind: .arrive, coordinateIndex: 1, instruction: "Arrive at Sample entrance",
                      spokenInstruction: "You have reached the sample entrance."),
        ],
        estimatedDuration: 88.8
    )
}
