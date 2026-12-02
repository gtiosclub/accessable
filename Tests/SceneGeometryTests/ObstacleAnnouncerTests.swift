import CoreGraphics
import Foundation
import Testing
import simd
@testable import SceneGeometry

@Suite("T16 — path announcements")
struct ObstacleAnnouncerTests {
    private func object(_ label: String = "chair", at distance: Double?, inPath: Bool = true, bearing: RelativeBearing = .ahead) -> ObstacleAlertInput {
        ObstacleAlertInput(
            detection: Detection(
                trackID: UUID(), label: label, confidence: 0.9,
                boundingBox: CGRect(x: 0.4, y: 0.4, width: 0.2, height: 0.3),
                distance: distance, bearing: bearing, origin: .geometric, isHazard: true
            ),
            isInPath: inPath
        )
    }

    private func chair(at distance: Double, inPath: Bool = true) -> ObstacleAlertInput {
        object(at: distance, inPath: inPath)
    }

    /// The three-band configuration, for tests of the band mechanics themselves.
    private func three() -> ObstacleAnnouncer {
        var announcer = ObstacleAnnouncer()
        announcer.thresholds = [3, 2, 1]
        return announcer
    }

    /// Feeds one frame per entry, `step` seconds apart, and returns what each frame announced.
    private func run(
        _ frames: [ObstacleAlertInput?],
        path: [PathAssessment?]? = nil,
        step: TimeInterval = 0.1,
        announcer: inout ObstacleAnnouncer
    ) -> [[AnnouncementEvent]] {
        frames.enumerated().map { index, frame in
            announcer.announcements(
                for: frame.map { [$0] } ?? [],
                hazards: [],
                path: path?[index],
                at: Double(index) * step
            )
        }
    }

    // MARK: Bands

    @Test("by default there are two bands: a warning at 2.5 m and a stop at 1.2 m")
    func defaultBands() {
        var announcer = ObstacleAnnouncer()
        let events = run([chair(at: 2.6), chair(at: 2.6), chair(at: 2.4), chair(at: 2.4), chair(at: 1.1), chair(at: 1.1)], announcer: &announcer)
        // Already confirmed at 2.5 m, so "Stop" comes on the first frame inside 1.2 m.
        #expect(events.map(\.count) == [0, 0, 0, 1, 1, 0])
        #expect(events[3].first?.priority == .high)
        #expect(events[3].first?.text == "Obstacle ahead. Keep right.")
        #expect(events[4].first?.priority == .critical)
        #expect(events[4].first?.text == "Stop. Keep right.")
        #expect(events[4].first?.haptic == .stop)
    }

    @Test("with three bands, the farthest is an information notice with the distance")
    func thresholdCrossings() {
        var announcer = three()
        let events = run([
            chair(at: 3.2, inPath: false), chair(at: 3.2, inPath: false),
            chair(at: 2.9), chair(at: 2.9),
            chair(at: 2.7),
            chair(at: 1.9), chair(at: 1.9),
            chair(at: 1.8),
            chair(at: 0.9), chair(at: 0.9),
        ], announcer: &announcer)

        #expect(events.map(\.count) == [0, 0, 0, 1, 0, 0, 1, 0, 1, 0])
        #expect(events[3].first?.priority == .normal)
        #expect(events[3].first?.haptic == .obstacleNear)
        #expect(events[3].first?.text == "Obstacle ahead, 3 metres. Keep right.")
        #expect(events[6].first?.priority == .high)
        #expect(events[6].first?.haptic == .obstacleNearer)
        #expect(events[6].first?.text == "Obstacle ahead. Keep right.")
        #expect(events[8].first?.priority == .critical)
        #expect(events[8].first?.text == "Stop. Keep right.")
    }

    @Test("an object first seen up close goes straight to the urgent announcement")
    func firstSeenClose() {
        var announcer = ObstacleAnnouncer()
        let events = run([chair(at: 0.8), chair(at: 0.8)], announcer: &announcer)
        #expect(events.map { $0.map(\.priority) } == [[], [.critical]])
    }

    @Test("a single frame of speckle is never spoken")
    func singleFrameIgnored() {
        var announcer = ObstacleAnnouncer()
        let events = run([chair(at: 0.8), nil, nil, chair(at: 2.4), nil, chair(at: 1.5), nil], announcer: &announcer)
        #expect(events.map(\.count) == Array(repeating: 0, count: events.count))
    }

    @Test("flickering out of the corridor does not repeat the announcement")
    func ignoresFlicker() {
        var announcer = three()
        let events = run([
            chair(at: 2.5), chair(at: 2.5), chair(at: 2.5, inPath: false), chair(at: 2.4),
            chair(at: 2.4, inPath: false), chair(at: 2.4),
        ], announcer: &announcer)
        #expect(events.map(\.count) == [0, 1, 0, 0, 0, 0])
    }

    @Test("an object sitting on a threshold does not toggle bands")
    func hysteresis() {
        var announcer = three()
        let events = run([
            chair(at: 1.95), chair(at: 1.95),
            chair(at: 2.2), chair(at: 2.2), chair(at: 2.2),
            chair(at: 1.9), chair(at: 1.9),
        ], announcer: &announcer)
        #expect(events.map(\.count) == [0, 1, 0, 0, 0, 0, 0])
    }

    @Test("moving away is silent, but coming back in is announced again")
    func recedingThenApproaching() {
        var announcer = three()
        let events = run([
            chair(at: 1.9), chair(at: 1.9),
            chair(at: 2.6), chair(at: 2.6),
            chair(at: 1.9), chair(at: 1.9),
        ], step: 1, announcer: &announcer)
        #expect(events.map(\.count) == [0, 1, 0, 0, 0, 1])
        #expect(events[5].first?.priority == .high)
    }

    @Test("the nearest thing in the path sets the state, whatever its identity")
    func nearestWins() {
        var announcer = ObstacleAnnouncer()
        let frame = [object("chair", at: 2.8), object("wall", at: 1.9), object("person", at: 2.2, inPath: false)]
        let first = announcer.announcements(for: frame, hazards: [], at: 0)
        let second = announcer.announcements(for: frame, hazards: [], at: 0.1)
        #expect(first.isEmpty)
        #expect(second.map(\.text) == ["Wall ahead. Keep right."])
    }

    // MARK: The map decides

    @Test("when the map is consulted, it decides whether the path is blocked")
    func mapDecides() {
        var announcer = ObstacleAnnouncer()
        let blocked = BlockedAhead(distance: 1.0)
        _ = announcer.announcements(for: [], hazards: [], blockedAhead: blocked, at: 0)
        let event = announcer.announcements(for: [], hazards: [], blockedAhead: blocked, at: 0.1).first
        #expect(event?.text == "Stop. Obstacle ahead. Turn slowly to find a clear way.")
        #expect(event?.priority == .critical)
    }

    @Test("a detection at the map's distance lends its name")
    func mapWithName() {
        var announcer = ObstacleAnnouncer()
        let blocked = BlockedAhead(distance: 1.0)
        let frame = [object("chair", at: 1.2), object("person", at: 3.0)]
        _ = announcer.announcements(for: frame, hazards: [], blockedAhead: blocked, at: 0)
        #expect(announcer.announcements(for: frame, hazards: [], blockedAhead: blocked, at: 0.1).first?.text == "Stop. Keep right.")
    }

    @Test("a detection the map does not confirm is not announced")
    func mapOverridesDetections() {
        var announcer = ObstacleAnnouncer()
        let clear = BlockedAhead(distance: nil)
        let counts = (0 ..< 4).map { announcer.announcements(for: [chair(at: 1.0)], hazards: [], blockedAhead: clear, at: Double($0) * 0.1).count }
        #expect(counts == [0, 0, 0, 0])
    }

    // MARK: Clearing and re-arming

    @Test("after a stop, an empty corridor sends one silent \"Path clear\" cue, as soon as it clears")
    func pathClear() {
        var announcer = ObstacleAnnouncer()
        // A plan with no way round, so no direction is given and none is answered.
        let events = run([chair(at: 0.9), chair(at: 0.9), nil, nil, nil, nil, nil],
                         path: Array(repeating: .blocked, count: 7), step: 0.5, announcer: &announcer)
        // clear after 1 s without it; the cue is silent, so it doesn't wait out the gap
        #expect(events.map(\.count) == [0, 1, 0, 0, 1, 0, 0])
        #expect(events[4].first?.text == "Path clear.")
        #expect(events[4].first?.hapticOnly == true)
        #expect(events[4].first?.dedupKey == "path-clear")
    }

    @Test("a warning that never became a stop is not followed by \"Path clear\"")
    func noClearAfterWarningOnly() {
        var announcer = ObstacleAnnouncer()
        let events = run([chair(at: 1.9), chair(at: 1.9), nil, nil, nil, nil, nil],
                         path: Array(repeating: .blocked, count: 7), step: 0.5, announcer: &announcer)
        #expect(events.map(\.count) == [0, 1, 0, 0, 0, 0, 0])
    }

    @Test("the same band re-entering right after clearing waits for the re-arm interval")
    func rearm() {
        var announcer = ObstacleAnnouncer()
        let events = run([
            chair(at: 0.9), chair(at: 0.9), nil, nil, nil, nil, nil,
            chair(at: 0.9), chair(at: 0.9), chair(at: 0.9),
        ], path: Array(repeating: .blocked, count: 10), step: 0.5, announcer: &announcer)
        // the silent clear at 2 s; the stop again only once 4 s have passed since it was said
        #expect(events.map(\.count) == [0, 1, 0, 0, 1, 0, 0, 0, 0, 1])
    }

    @Test("in Stop, standing still or holding back, the warning is not repeated")
    func noReminderWhileNotClosingIn() {
        var announcer = ObstacleAnnouncer()
        let events = run(Array(repeating: chair(at: 0.8), count: 10), step: 1, announcer: &announcer)
        #expect(events.map(\.count) == [0, 1, 0, 0, 0, 0, 0, 0, 0, 0])
    }

    @Test("in Stop, still walking towards it, the warning is repeated after the repeat interval")
    func reminderWhileClosingIn() {
        var announcer = ObstacleAnnouncer()
        // 1.1 m, creeping in to 0.5 m over ten seconds.
        let frames = (0 ..< 10).map { chair(at: 1.1 - Double($0) * 0.06) }
        let events = run(frames, step: 1, announcer: &announcer)
        #expect(events.map(\.count) == [0, 1, 0, 0, 0, 0, 0, 0, 0, 1])
        #expect(events[9].first?.priority == .critical)
    }

    // MARK: One warning per obstacle

    @Test("the way round is said once; the other side, once it holds, is said too")
    func advice() {
        var announcer = ObstacleAnnouncer()
        let left = PathAssessment(clearDirection: .left, sidestep: -0.7)
        let right = PathAssessment(clearDirection: .right, sidestep: 0.7)
        let events = run(
            Array(repeating: chair(at: 1.9), count: 10),
            path: [left, left] + Array(repeating: right, count: 8),
            step: 1,
            announcer: &announcer
        )
        // Right holds for a second (the debounce) before it replaces left, and is said once.
        #expect(events.map(\.count) == [0, 1, 0, 1, 0, 0, 0, 0, 0, 0])
        #expect(events[1].first?.text == "Obstacle ahead. One step left.")
        #expect(events[3].first?.text == "Obstacle ahead. One step right.")
        #expect(announcer.currentWarning?.side == .right)
    }

    @Test("walking on towards it is the second warning, with the direction as it is now")
    func secondWarningOnlyWhenWalkingOn() {
        var announcer = ObstacleAnnouncer()
        let left = PathAssessment(clearDirection: .left, sidestep: -0.7)
        let right = PathAssessment(clearDirection: .right, sidestep: 0.7)
        let events = run(
            [chair(at: 1.9), chair(at: 1.9), chair(at: 1.7), chair(at: 1.5), chair(at: 1.1), chair(at: 1.0)],
            path: [left, left, right, right, right, right],
            step: 1,
            announcer: &announcer
        )
        // The change of side is said when it holds, then "Stop" as the user walks on.
        #expect(events.map(\.count) == [0, 1, 0, 1, 1, 0])
        #expect(events[3].first?.text == "Obstacle ahead. One step right.")
        #expect(events[4].first?.text == "Stop. One step right.")
    }

    @Test("a warning first given without a way round is said again once one is found")
    func directionFoundLater() {
        var announcer = ObstacleAnnouncer()
        let right = PathAssessment(clearDirection: .right, sidestep: 0.7)
        let events = run(
            Array(repeating: chair(at: 1.9), count: 5),
            path: [.blocked, .blocked, .blocked, right, right],
            step: 1,
            announcer: &announcer
        )
        // (a new direction has to hold for a second before it counts)
        #expect(events.map(\.count) == [0, 1, 0, 0, 1])
        #expect(events[4].first?.text == "Obstacle ahead. One step right.")
    }

    @Test("with a far band, coming a band nearer is a buzz, not a second sentence")
    func middleBandIsABuzz() {
        var announcer = three()
        let events = run([chair(at: 2.9), chair(at: 2.9), chair(at: 1.9), chair(at: 1.9), chair(at: 0.9)],
                         step: 1, announcer: &announcer)
        let spoken = events.flatMap { $0 }
        #expect(spoken.map(\.hapticOnly) == [false, true, false])
        #expect(spoken.last?.priority == .critical)
    }

    @Test("passing it is silent: the clear only stops the warning's buzz")
    func clearIsSilent() {
        var announcer = ObstacleAnnouncer()
        let events = run([chair(at: 1.9), chair(at: 1.9), nil, nil, nil, nil], step: 0.5, announcer: &announcer)
        let clear = events.flatMap { $0 }.last
        #expect(clear?.dedupKey == ObstacleAnnouncer.straightAheadKey)
        #expect(clear?.hapticOnly == true)
        #expect(clear?.haptic == nil)
    }

    @Test("a direction that flips for one frame never reaches the user")
    func adviceDebounced() {
        var announcer = ObstacleAnnouncer()
        let left = PathAssessment(clearDirection: .left, sidestep: -0.7)
        let right = PathAssessment(clearDirection: .right, sidestep: 0.7)
        let events = run(
            Array(repeating: chair(at: 1.9), count: 8),
            path: [left, left, right, left, left, left, left, left],
            step: 1,
            announcer: &announcer
        )
        #expect(events.map(\.count) == [0, 1, 0, 0, 0, 0, 0, 0])
    }

    // The first warning is the one that leaves time to step aside, so it says which way.
    @Test("a three-band information notice says which way round")
    func adviceFarOut() {
        var announcer = three()
        let left = PathAssessment(clearDirection: .left, sidestep: -0.7)
        let events = run([chair(at: 2.9), chair(at: 2.9)], path: [left, left], announcer: &announcer)
        #expect(events[1].first?.text == "Obstacle ahead, 3 metres. One step left.")
    }

    @Test("a blocked path up close says so")
    func blocked() {
        var announcer = ObstacleAnnouncer()
        let events = run([object("wall", at: 0.7), object("wall", at: 0.7)], path: [.blocked, .blocked], announcer: &announcer)
        // What to do, not what it is: the screen shows the wall.
        #expect(events[1].first?.text == "Stop. No clear path. Turn around slowly.")
    }

    @Test("a blocked path with room on one side says which way to turn")
    func blockedWithTurn() {
        var announcer = ObstacleAnnouncer()
        var blocked = PathAssessment.blocked
        blocked.turn = .right
        let events = run([object("wall", at: 1.8), object("wall", at: 1.8)], path: [blocked, blocked], announcer: &announcer)
        // "to get round it", so it isn't taken for a route turn from Maps
        #expect(events[1].first?.text == "Wall ahead. Turn right to get round it.")
    }

    @Test("an obstacle at the corridor's edge is placed on its side")
    func sidePlacement() {
        var announcer = ObstacleAnnouncer()
        let chair = object("chair", at: 1.8, bearing: RelativeBearing(degrees: 20))
        let events = run([chair, chair], path: [.clear, .clear], announcer: &announcer)
        #expect(events[1].first?.text == "Obstacle ahead on your right. Keep left.")
    }

    // No LiDAR, or no plan yet: the object's own side still says which way is freer.
    @Test("without a path plan, something to one side says keep to the other")
    func sideWithoutAPlan() {
        var announcer = ObstacleAnnouncer()
        let bench = object("bench", at: 1.8, bearing: RelativeBearing(degrees: 20))
        let events = run([bench, bench], announcer: &announcer)
        #expect(events[1].first?.text == "Obstacle ahead on your right. Keep left.")

        var ahead = ObstacleAnnouncer()
        let wall = object("wall", at: 1.8)
        // straight ahead with nothing beside it: round it on the right by default
        #expect(run([wall, wall], announcer: &ahead)[1].first?.text == "Wall ahead. Keep right.")
    }

    // MARK: Which way round, synced with Maps

    /// Two frames of `frame`, returning the second frame's warning text.
    private func said(
        _ frame: [ObstacleAlertInput], path: PathAssessment? = nil,
        routeSide: TurnSide? = nil, avoiding: Set<TurnSide> = []
    ) -> String? {
        var announcer = ObstacleAnnouncer()
        _ = announcer.announcements(for: frame, hazards: [], path: path, at: 0, routeSide: routeSide, avoiding: avoiding)
        return announcer.announcements(
            for: frame, hazards: [], path: path, at: 0.1, routeSide: routeSide, avoiding: avoiding
        ).first?.text
    }

    @Test("a pole dead ahead always comes with a way round")
    func poleGetsADirection() {
        #expect(said([object("pole", at: 2)]) == "Pole ahead. Keep right.")
        #expect(said([object("pole", at: 1)]) == "Stop. Keep right.")
        // A pole just left of centre is passed on the right, just right of it on the left.
        #expect(said([object("pole", at: 2, bearing: RelativeBearing(degrees: 8))]) == "Pole ahead. Keep left.")
    }

    @Test("when Maps turns left next, a pole dead ahead is passed on the left")
    func keepsToTheRouteSide() {
        #expect(said([object("pole", at: 2)], routeSide: .left) == "Pole ahead. Keep left.")
        #expect(said([object("pole", at: 2)], routeSide: .right) == "Pole ahead. Keep right.")
        // The plan agrees the path past it is open: the route still picks the side.
        #expect(said([object("pole", at: 2)], path: .clear, routeSide: .left) == "Pole ahead. Keep left.")
    }

    @Test("not the route's side when something is coming from it, or standing there")
    func routeSideNotOpen() {
        let pole = object("pole", at: 2)
        #expect(said([pole], routeSide: .left, avoiding: [.left]) == "Pole ahead. Keep right.")
        let bin = object("bin", at: 2.5, inPath: false, bearing: RelativeBearing(degrees: -25))
        #expect(said([pole, bin], routeSide: .left) == "Pole ahead. Keep right.")
    }

    @Test("something to one side is passed on the other, whatever the route")
    func sideOfTheObjectWins() {
        let bench = object("bench", at: 1.8, bearing: RelativeBearing(degrees: 20))
        #expect(said([bench], routeSide: .right) == "Obstacle ahead on your right. Keep left.")
        // …and not towards something coming from the left: no advice beats a wrong one.
        #expect(said([bench], avoiding: [.left]) == "Obstacle ahead on your right. Slow down and step round it.")
    }

    @Test("a plan's sidestep is still what is said when the map has one")
    func planStillLeads() {
        let left = PathAssessment(clearDirection: .left, sidestep: -0.5)
        #expect(said([object("pole", at: 2)], path: left, routeSide: .right) == "Pole ahead. One step left.")
    }

    @Test("the screen's arrow shows the side that was said")
    func screenShowsTheSide() {
        var announcer = ObstacleAnnouncer()
        let pole = [object("pole", at: 2)]
        _ = announcer.announcements(for: pole, hazards: [], at: 0, routeSide: .left)
        _ = announcer.announcements(for: pole, hazards: [], at: 0.1, routeSide: .left)
        #expect(announcer.currentWarning?.side == .left)
        #expect(announcer.currentWarning?.advice == "Keep left")
    }

    // MARK: The same obstacle seen again

    private func pole(at distance: Double, place: SIMD3<Float>?) -> ObstacleAlertInput {
        ObstacleAlertInput(
            detection: Detection(
                trackID: UUID(), label: "pole", confidence: 0.9, boundingBox: CGRect(x: 0.45, y: 0.3, width: 0.1, height: 0.5),
                distance: distance, bearing: .ahead, origin: .geometric, isHazard: true, worldPosition: place
            ),
            isInPath: true
        )
    }

    /// Frames 0.5 s apart; nil is a frame where it dropped out of view.
    private func spoken(_ frames: [ObstacleAlertInput?], announcer: inout ObstacleAnnouncer) -> [AnnouncementEvent] {
        frames.enumerated().flatMap { index, frame in
            announcer.announcements(for: frame.map { [$0] } ?? [], hazards: [], at: Double(index) * 0.5)
        }.filter { $0.dedupKey?.hasPrefix("path-") == true && !$0.hapticOnly }
    }

    @Test("a pole that drops out of view and comes back is not said again")
    func flickerIsNotNews() {
        var announcer = ObstacleAnnouncer()
        let place: SIMD3<Float> = [0, 0, -2]
        let there = pole(at: 2, place: place)
        // seen, gone for 5 s (past the re-arm), seen again in the same place
        let frames: [ObstacleAlertInput?] = [there, there] + Array(repeating: nil, count: 10) + [there, there, there]
        #expect(spoken(frames, announcer: &announcer).count == 1)
    }

    @Test("the same pole come nearer, into Stop, is said")
    func nearerIsNews() {
        var announcer = ObstacleAnnouncer()
        let place: SIMD3<Float> = [0, 0, -2]
        let frames: [ObstacleAlertInput?] = [pole(at: 2, place: place), pole(at: 2, place: place)]
            + Array(repeating: nil, count: 10) + [pole(at: 1, place: place), pole(at: 1, place: place)]
        let said = spoken(frames, announcer: &announcer)
        #expect(said.count == 2)
        #expect(said.last?.priority == .critical)
    }

    @Test("a second pole somewhere else is a new warning")
    func anotherPlaceIsNews() {
        var announcer = ObstacleAnnouncer()
        let frames: [ObstacleAlertInput?] = [pole(at: 2, place: [0, 0, -2]), pole(at: 2, place: [0, 0, -2])]
            + Array(repeating: nil, count: 10) + [pole(at: 2, place: [0, 0, -7]), pole(at: 2, place: [0, 0, -7])]
        #expect(spoken(frames, announcer: &announcer).count == 2)
    }

    // MARK: Warnings held back downstream

    @Test("a warning the speech budget held back is tried again, not counted as said")
    func heldBackIsRetried() {
        var announcer = ObstacleAnnouncer()
        let pole = pole(at: 2, place: [0, 0, -2])
        _ = announcer.announcements(for: [pole], hazards: [], at: 0)
        let first = announcer.announcements(for: [pole], hazards: [], at: 0.1)
        #expect(first.count == 1)
        announcer.delivered([])   // dropped
        let retried = announcer.announcements(for: [pole], hazards: [], at: 0.2)
        #expect(retried.count == 1)
        announcer.delivered(retried)
        #expect(announcer.announcements(for: [pole], hazards: [], at: 0.3).isEmpty)
    }

    @Test("a step warning the budget held back is tried again")
    func heldBackStepIsRetried() {
        var announcer = ObstacleAnnouncer()
        let step = ElevationHazard(type: .stepDown, distance: 2, heightChange: -0.15)
        var said: [AnnouncementEvent] = []
        for frame in 0 ..< 4 { said = announcer.announcements(for: [], hazards: [step], at: Double(frame) * 0.1); if !said.isEmpty { break }; announcer.delivered(said) }
        #expect(said.count == 1)
        announcer.delivered([])   // dropped
        let retried = announcer.announcements(for: [], hazards: [step], at: 0.5)
        #expect(retried.count == 1)
    }

    // MARK: Eligibility and metadata

    @Test("objects beyond the outermost threshold, out of the path, or without a distance are ignored")
    func ignoresIneligible() {
        var announcer = ObstacleAnnouncer()
        let frame = [chair(at: 3.5), object(at: nil), chair(at: 1, inPath: false)]
        _ = announcer.announcements(for: frame, hazards: [], at: 0)
        #expect(announcer.announcements(for: frame, hazards: [], at: 0.1).isEmpty)
    }

    @Test("events outlast one sentence in the queue and carry a per-band dedup key")
    func eventMetadata() throws {
        var announcer = ObstacleAnnouncer()
        let now = Date(timeIntervalSinceReferenceDate: 0)
        _ = announcer.announcements(for: [chair(at: 1.5)], hazards: [], at: 0, now: now)
        let event = try #require(announcer.announcements(for: [chair(at: 1.5)], hazards: [], at: 0.1, now: now).first)

        #expect(event.expiresAt == now.addingTimeInterval(4))
        #expect(event.dedupKey?.hasPrefix("path-chair-0-") == true)
        #expect(event.bearing == .ahead)
        #expect(event.category == .hazard && event.source == .obstacleDetection)
    }

    // MARK: Surface hazards

    @Test("a drop-off is at least high priority and announced once per band")
    func dropOff() throws {
        var announcer = ObstacleAnnouncer()
        let far = [ElevationHazard(type: .dropOff, distance: 2.3, heightChange: -0.4)]
        let frames = (0 ..< 4).map { announcer.announcements(for: [], hazards: far, at: Double($0) * 0.1) }

        // Three frames to confirm a surface hazard, one more than an object.
        #expect(frames.map(\.count) == [0, 0, 1, 0])
        let event = try #require(frames[2].first)
        #expect(event.priority == .high)
        #expect(event.text == "Drop-off ahead, 2.5 metres. Slow down and keep back from the edge.")
        #expect(event.dedupKey == "surface-dropOff-0")
    }

    @Test("a drop-off within the stop band is a stop; a step is not")
    func hazardUrgency() {
        var announcer = ObstacleAnnouncer()
        let drop = [ElevationHazard(type: .dropOff, distance: 0.9, heightChange: -0.4)]
        _ = announcer.announcements(for: [], hazards: drop, at: 0)
        _ = announcer.announcements(for: [], hazards: drop, at: 0.1)
        let dropEvent = announcer.announcements(for: [], hazards: drop, at: 0.2).first
        #expect(dropEvent?.priority == .critical)
        #expect(dropEvent?.text == "Stop. Drop-off ahead. Step back and go round it.")

        var other = ObstacleAnnouncer()
        let step = [ElevationHazard(type: .stepDown, distance: 0.9, heightChange: -0.12)]
        _ = other.announcements(for: [], hazards: step, at: 0)
        _ = other.announcements(for: [], hazards: step, at: 0.1)
        let stepEvent = other.announcements(for: [], hazards: step, at: 0.2).first
        #expect(stepEvent?.priority == .high)
        // Obstruction Ahead → Warning, the haptics spec's one warning for any obstacle
        #expect(stepEvent?.haptic == .obstacleNearer)
        #expect(stepEvent?.text == "Step down ahead, 1 metre. Slow down and find the edge.")
    }

    @Test("a drop-off preempts an ordinary step when both confirm in one announcement cycle")
    func dropOffWinsHazardContention() {
        var announcer = ObstacleAnnouncer()
        // The nearer step is considered first, so this exercises the global admission gate:
        // the following drop-off must still be admitted as a higher-priority escalation.
        let hazards = [
            ElevationHazard(type: .stepDown, distance: 0.8, heightChange: -0.12),
            ElevationHazard(type: .dropOff, distance: 0.9, heightChange: -0.40),
        ]
        _ = announcer.announcements(for: [], hazards: hazards, at: 0)
        _ = announcer.announcements(for: [], hazards: hazards, at: 0.1)
        let events = announcer.announcements(for: [], hazards: hazards, at: 0.2)

        #expect(events.map(\.priority) == [.critical, .high])
        #expect(events.first?.text == "Stop. Drop-off ahead. Step back and go round it.")
    }

    @Test("a kerb that flickers is not announced again for the hazard repeat interval")
    func hazardFlicker() {
        var announcer = ObstacleAnnouncer()
        let kerb = [ElevationHazard(type: .stepUp, distance: 2.4, heightChange: 0.12)]
        var counts: [Int] = []
        for index in 0 ..< 15 {
            // Present for 1.5 s, gone for two, back again, over 7 s.
            let present = index < 3 || (6 ... 8).contains(index) || index >= 12
            counts.append(announcer.announcements(for: [], hazards: present ? kerb : [], at: Double(index) * 0.5).count)
        }
        #expect(counts == [0, 0, 1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0])
    }

    @Test("events carry the distance the engine scales obstacle haptics by")
    func eventsCarryDistance() throws {
        var announcer = ObstacleAnnouncer()
        var path: [AnnouncementEvent] = []
        for frame in 0 ..< 3 {
            path += announcer.announcements(for: [chair(at: 1.0)], hazards: [], at: Double(frame) * 0.1)
        }
        #expect(try #require(path.first).distance == 1.0)

        var kerbs = ObstacleAnnouncer()
        let kerb = [ElevationHazard(type: .stepDown, distance: 1.0, heightChange: -0.15)]
        var surface: [AnnouncementEvent] = []
        for frame in 0 ..< 4 {
            surface += kerbs.announcements(for: [], hazards: kerb, at: Double(frame) * 0.1)
        }
        #expect(try #require(surface.first).distance == 1.0)
    }

    @Test("holes in depth coverage are not spoken")
    func unknownHazardsSilent() {
        var announcer = ObstacleAnnouncer()
        let hole = [ElevationHazard(type: .unknown, distance: 1.5, heightChange: 0)]
        let counts = (0 ..< 4).map { announcer.announcements(for: [], hazards: hole, at: Double($0) * 0.1).count }
        #expect(counts == [0, 0, 0, 0])
    }

    // MARK: Spacing, now the shared speech budget's alone

    @Test("two things at once are spaced out by the speech budget, one per gap")
    func minimumInterval() {
        var announcer = ObstacleAnnouncer()
        var budget = SpeechBudget()
        let kerb = [ElevationHazard(type: .stepUp, distance: 2.4, heightChange: 0.12)]
        var said: [Int] = []
        for index in 0 ..< 9 {
            let time = Double(index) * 0.5
            let events = announcer.announcements(for: [chair(at: 2.4)], hazards: kerb, at: time)
            let admitted = budget.admit(events, at: time)
            announcer.delivered(admitted)
            said.append(admitted.count)
        }
        // Both are due at 0.5 s; the second waits for the 3 s gap.
        #expect(said.reduce(0, +) == 2)
        #expect(said[1] == 1)
        #expect(said.firstIndex(where: { $0 > 0 }) == 1)
        #expect(said.lastIndex(where: { $0 > 0 })! >= 7)
    }

    @Test("an escalation is not held back by the minimum interval, nor by confirmation")
    func escalationBypassesGate() {
        var announcer = ObstacleAnnouncer()
        let events = run([chair(at: 2.4), chair(at: 2.4), chair(at: 1.1), chair(at: 1.1)], announcer: &announcer)
        #expect(events.map(\.count) == [0, 1, 1, 0])
    }
}
