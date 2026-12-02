import CoreGraphics
import Foundation
import simd

/// One tracked object as the announcer sees it in a frame.
struct ObstacleAlertInput: Sendable {
    /// Must carry a `distance`; anything without one is ignored. Where that distance is an
    /// estimate rather than a measurement (T33), the bands act on `cautiousDistance`.
    let detection: Detection
    /// Whether the object is inside the walking corridor this frame.
    let isInPath: Bool
}

/// What the occupancy map says about the corridor straight ahead. Passing one makes the
/// map, not this frame's detections, decide whether the path is blocked; detections then
/// only supply the name of what blocks it.
struct BlockedAhead: Sendable, Equatable {
    /// Distance to the first occupied cell; nil when the corridor is free for the whole
    /// look-ahead.
    var distance: Float?
    /// Where that cell is in the world, so the same blockage seen again isn't news.
    var position: SIMD3<Float>?

    init(distance: Float?, position: SIMD3<Float>? = nil) {
        self.distance = distance
        self.position = position
    }
}

/// What the announcer is currently warning about, for the screen to show. The same decision
/// the voice made, with the same confirmation and hysteresis, so the two never disagree.
struct PathWarning: Sendable, Equatable {
    /// "Chair", "Wall", "Step down".
    let name: String
    let distance: Double?
    let isStop: Bool
    /// The way round, e.g. "Keep left", from the same debounced advice the voice uses.
    let advice: String?
    /// The track it is about, so the screen can outline it; nil for a surface hazard or an
    /// unnamed blockage from the map.
    let trackID: UUID?
    /// Which way the advice points, for an arrow on screen; nil when it is straight on.
    var side: TurnSide?
    /// How far to the side the clear line is, in metres, negative left; nil for a turn with
    /// no gap in view.
    var offset: Float?
}

/// Decides what the user hears about their path, and when. Owner: Computer Vision (1.1 / task T16).
///
/// The subject is the path, not each object. Whatever is nearest in the walking corridor
/// sets the state — clear, or blocked at one of the distance bands — and the user hears one
/// warning about it, always with what to do: the way round from `PathAssessment` ("Keep left"),
/// or how to find one. It is said again when there is a way round the user hasn't heard (the
/// first, or the other side), and when the user keeps going towards it: on reaching "Stop", and
/// in "Stop" when they are still closing in after `repeatInterval`. A band in between with
/// nothing new is a buzz. When the path clears, a silent event stops the warning's buzz.
/// `currentWarning`, which the screen shows, is only ever what has been passed on to be said.
///
/// What keeps it quiet:
/// - A band must hold for `confirmationFrames` frames before it counts, so one frame of
///   depth speckle says nothing. Moving from the warning band into "Stop" is the
///   exception: the object is already confirmed, and at 1.2 m there is no frame to spare.
/// - Leaving a band outward needs `hysteresis` metres beyond its threshold, so an object
///   sitting on a threshold does not toggle.
/// - How often anything is spoken is `SpeechBudget`'s decision, the one limit across every
///   announcer. A warning it holds back is undone (`delivered(_:)`) and tried again.
/// - Track identity is never relied on alone. Geometric obstacles get a fresh ID whenever their
///   cluster splits or their box jumps, so the same obstacle is also recognised by its world
///   position (`samePlaceRadius`): back in view with the same way round, it isn't said again.
///
/// Kerbs, steps and drop-offs follow the same band rules, one state per hazard type, and a
/// repeat is held back for `hazardRepeatInterval` because kerb detection flickers.
///
/// With an `alertFilter`, the user's distance replaces the outermost band and anything below
/// their danger bar is left out, except inside the "Stop" band, which is never filtered.
/// Drop-offs and stairs going down are never filtered either, and warn on `edgeThresholds`.
///
/// Output goes to the shared `AnnouncementSink`; the announcement engine (3.3) decides how
/// and whether to speak it, given the user's profile.
struct ObstacleAnnouncer: Sendable {
    /// Distance bands in metres, farthest first; the last is "stop". Two by default: a
    /// warning with the way round at 2.5 m, and "Stop" at 1.2 m. A third, farther band
    /// (e.g. `[3, 2, 1]`) adds an information-only notice with the distance.
    var thresholds: [Float] = [2.5, 1.2]
    /// How far beyond a band's threshold an object must move before it leaves the band.
    var hysteresis: Float = 0.35
    /// Consecutive analyzed frames a new band must hold before it is believed.
    var confirmationFrames = 2
    /// The same for kerbs and steps, which flicker more than objects do.
    var hazardConfirmationFrames = 3
    /// How long the corridor must stay empty before the path counts as clear.
    var clearAfter: TimeInterval = 1.0
    /// The same once the user has been told which way to go. They are moving onto the clear
    /// line and waiting to hear "Straight ahead now", so it comes sooner.
    var guidedClearAfter: TimeInterval = 0.4
    /// After the path clears, the same band is not announced again for this long. A
    /// detection flickering at the corridor edge would otherwise alternate with "Path clear".
    var rearmInterval: TimeInterval = 4.0
    /// While the path stays blocked, a different obstacle becoming the nearest is said, but no
    /// sooner than this after the last warning, so clutter that trades places can't chatter.
    var newObstacleInterval: TimeInterval = 3
    /// A new direction must hold for this long before it counts as a change of advice.
    var adviceStableFor: TimeInterval = 1.0
    /// While still in the nearest band, and still walking towards it, the warning is repeated
    /// at most this often.
    var repeatInterval: TimeInterval = 8.0
    /// How much nearer the subject must be than when last spoken about for a repeat: the user
    /// kept going towards it rather than stopping or stepping round.
    var closingDistance: Float = 0.3
    /// What the user asked to hear about. nil hears everything at `thresholds`.
    var alertFilter: AlertFilter?
    /// A detection this close to the map's blocked distance is what is blocking the path,
    /// and lends its name.
    var subjectTolerance: Float = 0.8
    /// A kerb or step at a band already spoken is not repeated for this long.
    var hazardRepeatInterval: TimeInterval = 8.0
    /// Surface hazards worth speaking. `.unknown` is a hole in depth coverage, which dark
    /// or glossy floors produce constantly; it stays in the observation for the UI only.
    var announcedHazardTypes: Set<ElevationHazardType> = [.stepUp, .stepDown, .dropOff, .stairsUp, .stairsDown]
    /// An announcement not delivered within this long is stale; the engine may drop it. Long
    /// enough to wait out one sentence already being spoken (a turn from Maps, say): a warning
    /// is announced once per band, so one that goes stale in the queue is never heard.
    var announcementLifetime: TimeInterval = 4

    /// Band state for one subject: the path, or one type of surface hazard.
    private struct BandState {
        /// The confirmed band, nil when nothing is within the outermost threshold.
        var band: Int?
        var candidate: Int?
        var candidateFrames = 0
        var lastPresent: TimeInterval = -.infinity
        /// Where it was last seen, in metres.
        var lastDistance: Float?
        /// The band last spoken in this episode; nil once the subject has cleared.
        var announcedBand: Int?
        var announcedDirection: ClearDirection?
        /// Whether this episode included a warning at 2 m or nearer, which earns "Path clear".
        var warned = false
        /// Whether this episode told the user which way to go, which earns "Straight ahead now".
        var directed = false
        /// Whether a spoken warning in this episode said which way to go.
        var spokeAdvice = false
        /// Where the subject was when last spoken about, so a repeat needs the user to have
        /// kept closing in.
        var spokenDistance: Float?
        /// The side the last spoken warning sent the user, so a different side is news.
        var spokenSide: TurnSide?
        /// The last band ever spoken and when, across episodes, for re-arming.
        var lastSpokenBand: Int?
        var lastSpoken: TimeInterval = -.infinity
        /// What the last spoken warning was about, across episodes: re-arming waits only for
        /// that same obstacle flickering at the corridor's edge, not for the next one.
        var lastSpokenTrack: UUID?
        var lastSpokenPosition: SIMD3<Float>?

        mutating func observe(
            distance: Float?, at time: TimeInterval, bands: [Float], rules: ObstacleAnnouncer,
            confirmationFrames: Int, immediateBand: Int? = nil
        ) {
            guard let distance else {
                // An absent frame breaks a run of consecutive sightings.
                candidate = nil
                candidateFrames = 0
                if time - lastPresent > (directed ? rules.guidedClearAfter : rules.clearAfter) { band = nil }
                return
            }
            lastPresent = time
            lastDistance = distance

            var observed = bands.lastIndex(where: { distance <= $0 })
            if let current = band, current < bands.count, (observed ?? -1) < current,
               distance <= bands[current] + rules.hysteresis {
                observed = current
            }
            if observed == band {
                candidate = nil
                candidateFrames = 0
                return
            }
            if observed == candidate {
                candidateFrames += 1
            } else {
                candidate = observed
                candidateFrames = 1
            }
            // Something already confirmed nearer than the outer band and now inside the
            // immediate one has been seen enough; a first sighting there has not.
            let escalates = band != nil && observed != nil && observed == immediateBand
            if candidateFrames >= confirmationFrames || escalates {
                band = observed
                candidate = nil
                candidateFrames = 0
            }
        }

        mutating func spoke(
            band: Int, direction: ClearDirection?, isStop: Bool, directed: Bool = false,
            withAdvice: Bool = false, side: TurnSide? = nil, about subject: Detection? = nil, at time: TimeInterval
        ) {
            if let side { spokenSide = side }
            if let subject {
                lastSpokenTrack = subject.trackID
                lastSpokenPosition = subject.worldPosition
            }
            announcedBand = band
            announcedDirection = direction
            lastSpokenBand = band
            lastSpoken = time
            spokenDistance = lastDistance
            if isStop { warned = true }
            if directed { self.directed = true }
            if withAdvice { spokeAdvice = true }
        }

        mutating func clearEpisode() {
            announcedBand = nil
            announcedDirection = nil
            warned = false
            directed = false
            spokeAdvice = false
            spokenSide = nil
            spokenDistance = nil
        }
    }

    private var path = BandState()
    /// The nearest in-path detection most recently seen; what the announcement describes.
    private var subject: Detection?
    /// Advice is debounced: a direction has to hold for `adviceStableFor` to replace the
    /// current one, so the map's momentary opinions never reach the user.
    private var stableDirection: ClearDirection?
    /// The side the advice currently sends the user and since when, so a change of side is
    /// only said once it has held for `adviceStableFor`.
    private var currentSideValue: TurnSide?
    private var currentSideSince: TimeInterval = -.infinity
    private var pendingDirection: ClearDirection?
    private var pendingSince: TimeInterval = -.infinity
    private var hazards: [ElevationHazardType: BandState] = [:]
    /// The debounced advice as of the last frame, phrased with that frame's detail when the
    /// two agree.
    private var advicePath: PathAssessment?
    /// The way round the subject worked out from the detections, for when the plan has no
    /// answer. Kept for the episode while it stays open, so it doesn't flip with the box.
    private var passSide: TurnSide?
    /// How far beside the subject, past it, another detection makes that side not open.
    var passClearance: Double = 1.5
    /// Where warnings were spoken, in world coordinates, the band, the side the user was sent
    /// and when. Something within `samePlaceRadius` of one is the same obstacle seen again: it
    /// drops out of view for a moment and comes back, and that is no reason to say it again,
    /// as long as the way round the user heard is still the way round.
    private var warnedPlaces: [WarnedPlace] = []
    private struct WarnedPlace { var position: SIMD3<Float>; var band: Int; var side: TurnSide?; var at: TimeInterval }
    /// How near a warned place something must be to be the same obstacle, in metres. LiDAR
    /// places a pole to well inside this; the next obstacle along is usually farther.
    var samePlaceRadius: Float = 1
    /// How long a warned place is remembered. Kept short: past this, the same obstacle met
    /// again is worth being told about again.
    var placeMemory: TimeInterval = 12

    /// The state from just before the last path warning was emitted, so it can be undone if that
    /// warning never reached the user (`delivered(_:)`): with one warning per obstacle, a
    /// warning dropped downstream and still counted as said would leave the user unwarned.
    private var undo: (id: UUID, path: BandState, warnedPlaces: [WarnedPlace])?

    /// Counts path warnings, to give each its own dedup key.
    private var warningSerial = 0
    private var hazardUndo: [(id: UUID, type: ElevationHazardType, state: BandState)] = []

    /// Tells the announcer which of its events were passed on (by `SpeechBudget`). A path
    /// warning that wasn't is undone, so it is tried again on the next frame.
    mutating func delivered(_ passedOn: [AnnouncementEvent]) {
        let passed = Set(passedOn.map(\.id))
        // A kerb or step is said once per band too, and its turn of the gap goes back with it.
        for (id, type, state) in hazardUndo where !passed.contains(id) {
            hazards[type] = state
        }
        hazardUndo = []
        // The screen shows only what was said, so it follows the undo.
        defer {
            undo = nil
            currentWarning = warning()
        }
        guard let undo, !passed.contains(undo.id) else { return }
        path = undo.path
        warnedPlaces = undo.warnedPlaces
    }

    /// What the path warning currently is, nil when the path is clear. Updated every frame.
    private(set) var currentWarning: PathWarning?

    /// The dedup key of "Straight ahead now", which `SpeechBudget` lets through: it answers
    /// the instruction just given.
    static let straightAheadKey = "path-straight"

    init() {}

    /// `thresholds` with the user's distance as the outermost band. The stop distance stays.
    private var bands: [Float] {
        guard let alertFilter, let stop = thresholds.last else { return thresholds }
        let farthest = alertFilter.maximumDistance
        guard farthest > stop else { return [stop] }
        let inner = thresholds.dropFirst().filter { $0 < farthest }
        return [farthest] + (inner.isEmpty ? [stop] : inner)
    }

    /// Updates the state with one frame and returns what should be announced, most urgent first.
    ///
    /// - Parameters:
    ///   - objects: Every detection this frame with its in-path flag.
    ///   - hazards: Kerbs, steps and drop-offs this frame.
    ///   - path: Where the open space is, when the geometry could tell.
    ///   - blockedAhead: The map's view of the corridor. When given, it decides the band.
    ///   - time: The frame's capture time in seconds (`ARFrame.timestamp`).
    ///   - isUserMoving: False while the user stands still; a "Stop" they already heard is
    ///     not repeated to someone who has stopped.
    ///   - now: Wall-clock time, used for the events' `createdAt` and `expiresAt`.
    ///   - routeSide: The side of Maps' next turn, when one is coming up. Going round on that
    ///     side is preferred when it is open.
    ///   - avoiding: Sides something is approaching from; not sent that way.
    mutating func announcements(
        for objects: [ObstacleAlertInput],
        hazards: [ElevationHazard],
        path assessment: PathAssessment? = nil,
        blockedAhead: BlockedAhead? = nil,
        at time: TimeInterval,
        isUserMoving: Bool = true,
        now: Date = .now,
        usesMetricUnits: Bool = true,
        routeSide: TurnSide? = nil,
        avoiding: Set<TurnSide> = []
    ) -> [AnnouncementEvent] {
        // What can be undone is only ever this frame's.
        undo = nil
        hazardUndo = []
        var events: [AnnouncementEvent] = []
        if let event = pathAnnouncement(
            for: objects, path: assessment, blockedAhead: blockedAhead, at: time, isUserMoving: isUserMoving, now: now,
            usesMetricUnits: usesMetricUnits, routeSide: routeSide, avoiding: avoiding
        ) {
            events.append(event)
        }
        events += hazardAnnouncements(for: hazards, at: time, now: now, usesMetricUnits: usesMetricUnits)
        currentWarning = warning()
        return events.sorted { $0.priority > $1.priority }
    }

    /// The most pressing confirmed warning: a stop before anything else, then the nearest.
    private func warning() -> PathWarning? {
        var best: PathWarning?
        func consider(_ candidate: PathWarning) {
            guard let current = best else { best = candidate; return }
            if candidate.isStop != current.isStop {
                if candidate.isStop { best = candidate }
            } else if (candidate.distance ?? .infinity) < (current.distance ?? .infinity) {
                best = candidate
            }
        }
        // Only what has been said: a warning still waiting on the speech budget, or one this
        // announcer chose not to repeat, isn't outlined or shown as an instruction.
        if let band = path.band, path.announcedBand != nil, let subject {
            let isStop = band == bands.count - 1
            consider(PathWarning(
                name: SpokenPhrasing.warningName(for: subject),
                distance: path.lastDistance.map(Double.init),
                isStop: isStop,
                advice: SpokenPhrasing.advice(for: advicePath, bearing: subject.bearing, critical: isStop, passSide: .judged(passSide))
                    .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: ".")) },
                // The outline goes round what was spoken about. While a different obstacle
                // waits to be said, it isn't outlined.
                trackID: path.lastSpokenTrack,
                side: side(of: advicePath) ?? spokenPassSide,
                offset: advicePath?.clearDirection == .blocked ? nil : advicePath?.sidestep
            ))
        }
        for (type, state) in hazards {
            guard let band = state.band, state.announcedBand != nil, let distance = state.lastDistance else { continue }
            let (priority, _) = urgency(of: type, band: band, of: hazardBands(for: type).count)
            consider(PathWarning(
                name: SpokenPhrasing.name(of: type), distance: Double(distance),
                isStop: priority == .critical, advice: nil, trackID: nil
            ))
        }
        return best
    }

    /// Which way advice sends the user: a sidestep or a turn, not a nudge within the corridor.
    private func side(of advice: PathAssessment?) -> TurnSide? {
        switch advice?.clearDirection {
        case .left: .left
        case .right: .right
        case .blocked: advice?.turn
        case .ahead, nil: nil
        }
    }

    /// The pass side when it is what the advice says: no plan, or a plan with nothing better.
    private var spokenPassSide: TurnSide? {
        guard let passSide else { return nil }
        switch advicePath?.clearDirection {
        case nil: return passSide
        case .ahead:
            if advicePath?.isNarrow == true { return nil }
            if let sidestep = advicePath?.sidestep, abs(sidestep) >= 0.15 { return nil }
            return passSide
        case .left, .right, .blocked: return nil
        }
    }

    /// Which way round `subject` to go, from what the camera sees beside it.
    ///
    /// Something to one side is passed on the other. Something dead ahead is passed on Maps'
    /// side when that is open, then on the side the box covers less. A side is not open when
    /// something is approaching from it, or another detection stands there within
    /// `passClearance` past the subject. nil when neither side is.
    static func passSide(
        of subject: Detection, among others: [Detection], routeSide: TurnSide?,
        avoiding: Set<TurnSide>, previous: TurnSide?, clearance: Double = 1.5
    ) -> TurnSide? {
        // The map's unnamed blockage has no box: nothing to say which side it covers.
        guard subject.boundingBox != .zero else { return nil }
        let degrees = subject.bearing?.degrees ?? 0
        let reach = (subject.cautiousDistance ?? subject.distance ?? 3) + clearance
        func isOpen(_ side: TurnSide) -> Bool {
            guard !avoiding.contains(side) else { return false }
            return !others.contains { other in
                guard other.id != subject.id, let distance = other.cautiousDistance ?? other.distance,
                      distance <= reach, let bearing = other.bearing?.degrees else { return false }
                // Beside the line of travel on that side, not far off to it.
                return side == .left ? (-60 ... -5).contains(bearing) : (5 ... 60).contains(bearing)
            }
        }
        switch subject.bearing?.side {
        case .slightlyRight, .right: return isOpen(.left) ? .left : nil
        case .slightlyLeft, .left: return isOpen(.right) ? .right : nil
        default: break
        }
        let covers: TurnSide = degrees <= 0 ? .right : .left
        let order = [routeSide, previous, covers, covers == .left ? .right : .left].compactMap { $0 }
        return order.first(where: isOpen)
    }

    /// Bands for an edge someone can fall from (a drop-off, stairs going down), farthest
    /// first. "Stop" comes at 2 m rather than 1.2 m: at walking pace that is under a
    /// second and a half, and the edge has to be found before the foot goes over it.
    var edgeThresholds: [Float] = [3.0, 2.0]

    /// A drop-off or stairs going down warns from at least `edgeThresholds`, whatever the
    /// user chose, and says "Stop" at 2 m.
    private func hazardBands(for type: ElevationHazardType) -> [Float] {
        guard type.isFallRisk, let warn = edgeThresholds.first, let stop = edgeThresholds.last else { return bands }
        return [max(bands.first ?? warn, warn), stop]
    }

    // MARK: - The path

    private mutating func pathAnnouncement(
        for objects: [ObstacleAlertInput],
        path assessment: PathAssessment?,
        blockedAhead: BlockedAhead?,
        at time: TimeInterval,
        isUserMoving: Bool,
        now: Date,
        usesMetricUnits: Bool,
        routeSide: TurnSide?,
        avoiding: Set<TurnSide>
    ) -> AnnouncementEvent? {
        let bands = self.bands
        let stopDistance = Double(bands.last ?? 0)
        // Banding uses the nearest distance consistent with each detection, so an estimate
        // warns at the near end of its uncertainty. On a measured distance this is the
        // distance itself, so LiDAR devices band exactly as they did before.
        let candidates = objects
            .filter { $0.isInPath && $0.detection.cautiousDistance != nil }
            .sorted { $0.detection.cautiousDistance! < $1.detection.cautiousDistance! }
        // Below the user's danger bar is left out, unless it is close enough for "Stop".
        let isAudible = { (input: ObstacleAlertInput) -> Bool in
            guard let alertFilter else { return true }
            return alertFilter.allows(DangerLevel(of: input.detection)) || input.detection.cautiousDistance! <= stopDistance
        }
        let inPath = candidates.filter(isAudible)

        // The map decides whether the path is blocked by geometry; detections say what by.
        var distance: Float? = if let blockedAhead {
            blockedAhead.distance
        } else {
            inPath.first.flatMap { $0.detection.cautiousDistance.map(Float.init) }
        }
        // The map can't name what it found. If everything at that distance is below the bar,
        // the blockage is something the user chose not to hear about.
        if let blocked = distance, blockedAhead != nil {
            let there = candidates.filter { abs(Float($0.detection.cautiousDistance!) - blocked) <= subjectTolerance }
            if !there.isEmpty, !there.contains(where: isAudible) { distance = nil }
        }
        // Something the model recognized in the path, measured, and the tracker believed,
        // counts even where the map has nothing yet: the map needs several looks before a
        // cell is occupied, and misses what LiDAR returns little from (a table's thin
        // pedestal, a dark bin, glass). Geometric obstacles stay the map's to judge, since
        // they come from the same depth and the map is what filters their speckle.
        if blockedAhead != nil,
           let recognized = inPath.first(where: { $0.detection.origin == .model })?.detection.cautiousDistance.map(Float.init) {
            distance = min(distance ?? recognized, recognized)
        }
        if let distance {
            if let match = inPath.first(where: { abs(Float($0.detection.cautiousDistance!) - distance) <= subjectTolerance }) {
                subject = match.detection
            } else if blockedAhead != nil {
                subject = Detection(
                    label: Detection.obstacleLabel, confidence: 1, boundingBox: .zero,
                    distance: Double(distance), bearing: .ahead, origin: .geometric, isHazard: true,
                    worldPosition: blockedAhead?.position
                )
            }
        }
        path.observe(
            distance: distance, at: time, bands: bands, rules: self,
            confirmationFrames: confirmationFrames, immediateBand: bands.count - 1
        )
        let direction = debouncedDirection(assessment?.clearDirection, at: time)
        // Phrase the debounced direction, with the current assessment's detail when they agree.
        advicePath = if let direction {
            assessment?.clearDirection == direction ? assessment : PathAssessment(clearDirection: direction, sidestep: nil)
        } else {
            nil
        }

        // Seen this frame, rather than held while the clear is confirmed. A way round worked
        // out from a frame without the obstacle in it is a way round nothing.
        let seenNow = distance != nil
        if path.band != nil, seenNow, let subject {
            passSide = Self.passSide(
                of: subject, among: objects.map(\.detection), routeSide: routeSide,
                avoiding: avoiding, previous: passSide, clearance: passClearance
            )
        }

        guard let band = path.band else {
            passSide = nil
            // The next obstacle's way round is its own, not this one's held over.
            stableDirection = nil
            pendingDirection = nil
            // The corridor is clear. Say so once if the user was warned or told which way to
            // go, then start over.
            guard path.announcedBand != nil else { return nil }
            // Both clears are silent, so neither uses up the gap a new warning would wait for.
            if path.directed {
                path.clearEpisode()
                return AnnouncementEvent(
                    category: .hazard,
                    priority: .high,
                    text: SpokenPhrasing.straightAhead,
                    bearing: .ahead,
                    source: .obstacleDetection,
                    topic: .openingsAndObstacles,
                    createdAt: now,
                    expiresAt: now.addingTimeInterval(announcementLifetime),
                    dedupKey: Self.straightAheadKey,
                    // Silent: the warning was said once with the way round. This only stops its buzz.
                    hapticOnly: true
                )
            }
            guard path.warned else {
                path.clearEpisode()
                return nil
            }
            path.clearEpisode()
            return AnnouncementEvent(
                category: .hazard,
                priority: .normal,
                text: SpokenPhrasing.pathClear,
                bearing: .ahead,
                source: .obstacleDetection,
                topic: .openingsAndObstacles,
                createdAt: now,
                expiresAt: now.addingTimeInterval(announcementLifetime),
                dedupKey: "path-clear",
                // Silent, as above: it stops the warning's buzz without another sentence.
                hapticOnly: true
            )
        }

        let stopBand = bands.count - 1
        guard let subject else { return nil }
        let hasAdvice = SpokenPhrasing.advice(
            for: advicePath, bearing: subject.bearing, critical: false, passSide: .judged(passSide)
        ) != nil
        let currentSide = side(of: advicePath) ?? spokenPassSide
        // A way round the user hasn't heard: the first one this episode, or the other side
        // from the one they were sent. Both are said whatever the band does, since a warning
        // that only identifies the obstacle leaves the user with nothing to do.
        let directionFound = seenNow && hasAdvice && !path.spokeAdvice
        // Whether this is what the last warning was about. Nothing to tell them apart by (no
        // track in common, no positions) counts as the same.
        let sameAsLastSpoken: Bool = {
            if let track = subject.trackID, track == path.lastSpokenTrack { return true }
            if let here = subject.worldPosition, let there = path.lastSpokenPosition {
                // The map's own blockage has no track, and its position is the point on the
                // walking line where the map is blocked: turning the phone slides it along a
                // wall. Matched loosely, by angle more than by metres.
                let isLoose = subject.trackID == nil || path.lastSpokenTrack == nil
                // A 30° sweep either way moves it by about its own distance.
                let radius = isLoose ? max(samePlaceRadius, Float(subject.distance ?? 0)) : samePlaceRadius
                return simd_distance(here, there) <= radius
            }
            return true
        }()
        // The path never cleared, but what blocks it now is something else: in a plaza of
        // tables and planters the corridor stays blocked from one to the next, and each one
        // is news. Not when it is back where it was already said, with the same way round.
        let newObstacle = seenNow && !sameAsLastSpoken && time - path.lastSpoken >= newObstacleInterval
            && !(subject.worldPosition.map { position in
                warnedPlaces.contains { simd_distance($0.position, position) <= samePlaceRadius && $0.side == currentSide && $0.side != nil }
            } ?? false)
        if currentSide != currentSideValue {
            currentSideValue = currentSide
            currentSideSince = time
        }
        // The other side from the one said, once it has held: a box's bearing jitters across
        // the middle, and each flip would otherwise be said.
        let sideChanged = seenNow && currentSide != nil && path.spokenSide != nil && currentSide != path.spokenSide
            && time - currentSideSince >= adviceStableFor && time - path.lastSpoken >= newObstacleInterval
        // One warning per obstacle, with the way round. It is said again when the way round is
        // new or has changed, and when the user keeps going towards it: into "Stop", or still
        // closing in once there. A nearer band in between with nothing new to say is a buzz.
        let shouldSpeak: Bool
        var escalationBuzz = false
        if let announced = path.announcedBand {
            if band > announced {
                shouldSpeak = true
                escalationBuzz = band != stopBand && !directionFound && !sideChanged && !newObstacle
            } else if band == announced {
                let closer = (path.lastDistance ?? .infinity) <= (path.spokenDistance ?? .infinity) - closingDistance
                let keptGoing = band == stopBand && isUserMoving && closer && time - path.lastSpoken >= repeatInterval
                shouldSpeak = directionFound || sideChanged || newObstacle || keptGoing
            } else {
                // Receding: nothing to say, but coming back in is news again. Unless what's
                // there now is a different obstacle.
                path.announcedBand = band
                shouldSpeak = newObstacle
            }
        } else {
            // A new episode. Re-announcing the band just spoken, right after clearing, about the
            // same obstacle is the corridor-edge flicker this is meant to silence. The next
            // obstacle along is news however soon it comes.
            let rearmed = path.lastSpokenBand.map {
                band > $0 || time - path.lastSpoken >= rearmInterval || !sameAsLastSpoken
            } ?? true
            shouldSpeak = rearmed
        }
        guard shouldSpeak else { return nil }

        // A new episode about something already warned about, at a place within
        // `samePlaceRadius` and no nearer than then, is that obstacle again: it dropped out of
        // view and came back. Nothing is sent, not even a buzz, which the engine would speak to
        // someone with haptics off; the episode counts as told, so coming nearer is still news.
        // Only when that warning gave a way round and it is still the way round: otherwise the
        // user would have an obstacle with nothing said about how to get past it.
        warnedPlaces.removeAll { time - $0.at > placeMemory }
        if path.announcedBand == nil, let position = subject.worldPosition,
           warnedPlaces.contains(where: {
               simd_distance($0.position, position) <= samePlaceRadius && band <= $0.band
                   && $0.side != nil && $0.side == currentSide
           }) {
            path.spoke(band: band, direction: direction, isStop: band == stopBand, withAdvice: true,
                       side: currentSide, about: subject, at: time)
            return nil
        }

        // Obstruction Ahead → Warning, even when the speech says which way to go round it.
        let (priority, haptic) = urgency(ofBand: band, of: bands.count)
        let before = (path, warnedPlaces)
        // Every new obstacle is said, with what to do; only a nearer band with nothing new is a buzz.
        let hapticOnly = escalationBuzz
        path.spoke(
            band: band, direction: direction, isStop: band == stopBand,
            directed: !hapticOnly && currentSide != nil,
            withAdvice: !hapticOnly && hasAdvice,
            side: hapticOnly ? nil : currentSide, about: hapticOnly ? nil : subject, at: time
        )
        if !hapticOnly, let position = subject.worldPosition {
            warnedPlaces.removeAll { simd_distance($0.position, position) <= samePlaceRadius }
            warnedPlaces.append(WarnedPlace(position: position, band: band, side: currentSide, at: time))
        }
        warningSerial += 1
        let event = AnnouncementEvent(
            category: .hazard,
            priority: priority,
            text: SpokenPhrasing.guidance(
                for: subject, priority: priority, path: advicePath, passSide: .judged(passSide), usesMetricUnits: usesMetricUnits
            ),
            haptic: haptic,
            distance: subject.distance,
            bearing: subject.bearing,
            source: .obstacleDetection,
            topic: .openingsAndObstacles,
            createdAt: now,
            expiresAt: now.addingTimeInterval(announcementLifetime),
            // Each warning its own key: this announcer already keeps from repeating itself, and the
            // engine's 4 s duplicate check would otherwise drop a second pole right after a first.
            dedupKey: "path-\(subject.label)-\(band)-\(warningSerial)",
            hapticOnly: hapticOnly
        )
        undo = (event.id, before.0, before.1)
        return event
    }

    // MARK: - Surface hazards

    private mutating func hazardAnnouncements(
        for hazards: [ElevationHazard],
        at time: TimeInterval,
        now: Date,
        usesMetricUnits: Bool
    ) -> [AnnouncementEvent] {
        // The ground profile is sampled inside the corridor, so a hazard is always in the
        // path. Only the nearest of each type matters.
        var nearest: [ElevationHazardType: ElevationHazard] = [:]
        for hazard in hazards where announcedHazardTypes.contains(hazard.type)
            && (hazard.type.isFallRisk || alertFilter?.allows(DangerLevel(of: hazard.type)) ?? true) {
            if hazard.distance < (nearest[hazard.type]?.distance ?? .infinity) {
                nearest[hazard.type] = hazard
            }
        }

        // While a flight is being warned about, its own risers are not warned about one by one:
        // a frame the stair detector misses would otherwise let "Step down" through after
        // "Stairs going down". Drop-offs and anything nearer than the flight still are.
        for (flight, riser) in [(ElevationHazardType.stairsDown, ElevationHazardType.stepDown), (.stairsUp, .stepUp)] {
            let state = self.hazards[flight]
            guard let start = nearest[flight]?.distance ?? (state?.band != nil ? state?.lastDistance : nil),
                  let step = nearest[riser], step.distance >= start - 0.3 else { continue }
            nearest[riser] = nil
        }

        var events: [AnnouncementEvent] = []
        // Present hazards nearest first, then the absent ones so their state can clear.
        let order = announcedHazardTypes.sorted {
            (nearest[$0]?.distance ?? .infinity, $0.rawValue) < (nearest[$1]?.distance ?? .infinity, $1.rawValue)
        }
        for type in order {
            var state = self.hazards[type] ?? BandState()
            defer { self.hazards[type] = state }
            let hazard = nearest[type]
            let hazardBands = hazardBands(for: type)
            state.observe(
                distance: hazard?.distance, at: time, bands: hazardBands, rules: self, confirmationFrames: hazardConfirmationFrames
            )

            guard let band = state.band else {
                state.clearEpisode()
                continue
            }
            // Still within a band but not seen this frame: a flicker, nothing to decide.
            guard let hazard else { continue }
            if let announced = state.announcedBand {
                guard band > announced else {
                    if band < announced { state.announcedBand = band }
                    continue
                }
            }
            let rearmed = state.lastSpokenBand.map { band > $0 || time - state.lastSpoken >= hazardRepeatInterval } ?? true
            guard rearmed else { continue }

            let (priority, haptic) = urgency(of: hazard.type, band: band, of: hazardBands.count)
            let before = state
            state.spoke(band: band, direction: nil, isStop: priority == .critical, at: time)
            let event = AnnouncementEvent(
                category: .hazard,
                priority: priority,
                text: SpokenPhrasing.guidance(for: hazard, priority: priority, usesMetricUnits: usesMetricUnits),
                haptic: haptic,
                distance: Double(hazard.distance),
                bearing: .ahead,
                source: .obstacleDetection,
                topic: .openingsAndObstacles,
                createdAt: now,
                expiresAt: now.addingTimeInterval(announcementLifetime),
                dedupKey: "surface-\(hazard.type.rawValue)-\(band)"
            )
            hazardUndo.append((event.id, type, before))
            events.append(event)
        }
        return events
    }

    /// The direction to act on: the current one until a different one has held for
    /// `adviceStableFor`. The very first direction is taken at once.
    private mutating func debouncedDirection(_ observed: ClearDirection?, at time: TimeInterval) -> ClearDirection? {
        guard let observed else { return stableDirection }
        if stableDirection == nil {
            stableDirection = observed
            return observed
        }
        if observed == stableDirection {
            pendingDirection = nil
        } else if observed == pendingDirection {
            if time - pendingSince >= adviceStableFor {
                stableDirection = observed
                pendingDirection = nil
            }
        } else {
            pendingDirection = observed
            pendingSince = time
        }
        return stableDirection
    }

    // MARK: - Shared rules

    private func urgency(ofBand band: Int, of count: Int) -> (priority: AnnouncementPriority, haptic: HapticID) {
        switch count - 1 - band {
        case 0: (.critical, .stop)
        case 1: (.high, .obstacleNearer)
        default: (.normal, .obstacleNear)
        }
    }

    /// A drop-off or stairs going down is a fall risk at any distance and gets "Stop" up
    /// close; a kerb, a step or stairs going up is something to be ready for, so it tops out
    /// at high priority.
    private func urgency(
        of type: ElevationHazardType, band: Int, of count: Int
    ) -> (priority: AnnouncementPriority, haptic: HapticID) {
        let (priority, haptic) = urgency(ofBand: band, of: count)
        switch type {
        case .dropOff, .stairsDown:
            return priority < .high ? (.high, .obstacleNearer) : (priority, haptic)
        default:
            return priority == .critical ? (.high, .obstacleNearer) : (priority, haptic)
        }
    }
}

extension ElevationHazardType {
    /// An edge someone can fall from: warned earlier, said "Stop" farther out, never filtered.
    var isFallRisk: Bool { self == .dropOff || self == .stairsDown }
}
