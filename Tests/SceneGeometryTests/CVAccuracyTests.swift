import CoreGraphics
import Foundation
import Testing
@testable import SceneGeometry

// Stairs, the surface check, the size check and "every warning says what to do".

/// A flight of `risers` steps of `riser` metres on `tread`-metre treads, starting at `start`,
/// after level ground; going down when `riser` is negative. Sampled every 0.1 m, as
/// `groundProfile` bins it.
private func stairs(start: Float = 1.0, risers: Int = 5, riser: Float = -0.17, tread: Float = 0.28, to end: Float = 4) -> [GroundSample] {
    stride(from: Float(0.5), through: end, by: 0.1).map { distance in
        let step = distance < start ? 0 : min(Int((distance - start) / tread) + 1, risers)
        return GroundSample(forwardDistance: distance, height: Float(step) * riser)
    }
}

@Suite("Stairs from the ground profile")
struct StairDetectorTests {
    @Test("a flight going down is stairs going down, where the first riser is")
    func stairsDown() throws {
        let hazard = try #require(detectStairs(samples: stairs()))
        #expect(hazard.type == .stairsDown)
        #expect(abs(hazard.distance - 1.0) <= 0.3)
        #expect(hazard.heightChange < -0.4)
    }

    @Test("a flight going up is stairs going up")
    func stairsUp() throws {
        let hazard = try #require(detectStairs(samples: stairs(riser: 0.17)))
        #expect(hazard.type == .stairsUp)
    }

    @Test("a single kerb is not a flight")
    func kerbIsNotStairs() {
        let kerb = stride(from: Float(0.5), through: 4, by: 0.1).map {
            GroundSample(forwardDistance: $0, height: $0 < 1.5 ? 0 : -0.15)
        }
        #expect(detectStairs(samples: kerb) == nil)
    }

    @Test("a ramp is not a flight")
    func rampIsNotStairs() {
        let ramp = stride(from: Float(0.5), through: 4, by: 0.1).map {
            GroundSample(forwardDistance: $0, height: -max($0 - 1, 0) / 12)
        }
        #expect(detectStairs(samples: ramp) == nil)
    }

    @Test("a steep, even bank is not a flight: stairs have flat treads between risers")
    func smoothBankIsNotStairs() {
        let bank = stride(from: Float(0.5), through: 4, by: 0.1).map {
            GroundSample(forwardDistance: $0, height: -max($0 - 1, 0) * 0.5)
        }
        #expect(detectStairs(samples: bank) == nil)
    }

    @Test("the flight replaces the risers it is made of; a nearer kerb stays")
    func mergingReplacesRisers() {
        let kerb = ElevationHazard(type: .stepDown, distance: 0.6, heightChange: -0.12)
        let risers = [1.0, 1.3, 1.6].map { ElevationHazard(type: .stepDown, distance: $0, heightChange: -0.17) }
        let flight = ElevationHazard(type: .stairsDown, distance: 1.0, heightChange: -0.85)

        let merged = mergingStairs(flight, into: [kerb] + risers)
        #expect(merged.map(\.type) == [.stepDown, .stairsDown])
        #expect(mergingStairs(nil, into: risers) == risers)
    }

    @Test("stairs going down are the stairs surface, for descriptions")
    func stairsAreAFallRisk() {
        #expect(ElevationHazardType.stairsDown.isFallRisk)
        #expect(ElevationHazardType.dropOff.isFallRisk)
        #expect(!ElevationHazardType.stairsUp.isFallRisk)
        #expect(DangerLevel(of: .stairsDown) == .critical)
    }
}

@Suite("Segmentation may not silence a measured fall")
struct SurfaceCheckTests {
    @Test("a 50 cm drop with concrete on both sides is kept: a loading dock looks like that")
    func measuredFallIsKept() {
        let dock = ElevationHazard(type: .dropOff, distance: 2, heightChange: -0.5)
        #expect(checkingSurface([dock]) { _ in .pavement } == [dock])
    }

    @Test("a small or unmeasured fall on the same flat floor is still a hole in depth")
    func smallFallIsDismissed() {
        let rug = ElevationHazard(type: .stepDown, distance: 2, heightChange: -0.12)
        let hole = ElevationHazard(type: .dropOff, distance: 2, heightChange: 0)
        let checked = checkingSurface([rug, hole]) { _ in .floor }
        #expect(checked.map(\.type) == [.unknown, .unknown])
    }

    @Test("stairs are never dismissed")
    func stairsKept() {
        let flight = ElevationHazard(type: .stairsDown, distance: 2, heightChange: 0)
        #expect(checkingSurface([flight]) { _ in .floor } == [flight])
    }
}

@Suite("A measured distance must fit the object's size")
struct DepthSizeCheckTests {
    // A person-sized box that, by size alone, is 4 to 5 m away.
    private let personRange: ClosedRange<Float> = 4 ... 5

    @Test("a distance that fits is used")
    func fits() {
        #expect(judgeDepth(4.4, label: "person", sizeRange: personRange) == .useDepth)
    }

    @Test("LiDAR far nearer than the size says hit something in front: use the size")
    func somethingInFront() {
        #expect(judgeDepth(1.0, label: "person", sizeRange: personRange) == .useSizeEstimate)
    }

    @Test("a person far beyond what their box allows is not a person")
    func impossibleSizeIsRejected() {
        #expect(judgeDepth(12, label: "person", sizeRange: personRange) == .reject)
        #expect(judgeDepth(12, label: "car", sizeRange: personRange) == .reject)
    }

    @Test("furniture is never rejected for its size, and no prior means no check")
    func onlyPeopleAndVehiclesAreChecked() {
        #expect(judgeDepth(12, label: "chair", sizeRange: personRange) == .useDepth)
        #expect(judgeDepth(12, label: "person", sizeRange: nil) == .useDepth)
    }
}

@Suite("Stairs and drop-offs are warned like the falls they are")
struct FallRiskAnnouncementTests {
    private func announce(_ hazard: ElevationHazard, frames: Int = 3) -> [AnnouncementEvent] {
        var announcer = ObstacleAnnouncer()
        var events: [AnnouncementEvent] = []
        for frame in 0 ..< frames {
            events += announcer.announcements(for: [], hazards: [hazard], at: Double(frame) * 0.1)
        }
        return events
    }

    @Test("stairs going down at 1.8 m are Stop, with what to do")
    func stairsDownIsStop() throws {
        let event = try #require(announce(ElevationHazard(type: .stairsDown, distance: 1.8, heightChange: -0.85)).first)
        #expect(event.priority == .critical)
        #expect(event.text == "Stop. Stairs going down ahead. Find the edge and the handrail before going on.")
    }

    @Test("stairs going down at 2.8 m are a warning, already beyond the ordinary warning distance")
    func stairsDownWarnsEarly() throws {
        let event = try #require(announce(ElevationHazard(type: .stairsDown, distance: 2.8, heightChange: -0.85)).first)
        #expect(event.priority == .high)
        #expect(event.text.hasSuffix("Slow down and find the handrail."))
    }

    @Test("stairs going up are something to be ready for, never Stop")
    func stairsUpIsHighAtMost() throws {
        let event = try #require(announce(ElevationHazard(type: .stairsUp, distance: 1.0, heightChange: 0.85)).first)
        #expect(event.priority == .high)
    }
}

@Suite("Every warning says what to do")
struct ActionableWarningTests {
    /// The first word of an instruction. A warning's last sentence must start with one.
    private let actions = [
        "Slow", "Turn", "Keep", "Step", "Wait", "Stay", "Find", "Check", "Stop", "Go", "Bear",
        "One", "Two", "Three", "Line", "Move", "Narrow", "No",
    ]

    private func endsWithAction(_ text: String) -> Bool {
        let sentences = text.split(separator: ".").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard sentences.count >= 2, let last = sentences.last else { return false }
        return actions.contains { last.hasPrefix($0) }
    }

    private func detection(_ label: String, bearing: Double = 0, distance: Double = 2) -> Detection {
        Detection(
            label: label, confidence: 0.9, boundingBox: CGRect(x: 0.4, y: 0.3, width: 0.2, height: 0.4),
            distance: distance, bearing: RelativeBearing(degrees: bearing), origin: .model, isHazard: true
        )
    }

    @Test("an obstacle with no way round known still says what to do, at every urgency")
    func obstacleWithoutAdvice() {
        for priority in [AnnouncementPriority.normal, .high, .critical] {
            for label in ["chair", "person", "obstacle", "wall"] {
                let text = SpokenPhrasing.guidance(for: detection(label), priority: priority, path: nil)
                #expect(endsWithAction(text), "\(label) at \(priority): \(text)")
            }
        }
    }

    @Test("Stop, obstacle ahead, comes with how to get past it")
    func stopObstacleAhead() {
        let text = SpokenPhrasing.guidance(for: detection("obstacle"), priority: .critical, path: nil)
        #expect(text == "Stop. Obstacle ahead. Turn slowly to find a clear way.")
    }

    @Test("a blocked path with no side open yet still says what to do short of Stop")
    func blockedWithoutTurn() {
        let blocked = PathAssessment(clearDirection: .blocked, sidestep: nil)
        let text = SpokenPhrasing.guidance(for: detection("wall"), priority: .high, path: blocked)
        #expect(text == "Wall ahead. No clear path. Slow down and turn slowly to find one.")
    }

    @Test("every kerb, step, drop-off and stair warning says what to do")
    func surfaceHazards() {
        for type in ElevationHazardType.allCases {
            for priority in [AnnouncementPriority.normal, .high, .critical] {
                let text = SpokenPhrasing.guidance(for: ElevationHazard(type: type, distance: 2, heightChange: -0.2), priority: priority)
                #expect(endsWithAction(text), "\(type) at \(priority): \(text)")
            }
        }
    }

    @Test("something approaching says whether to wait or step aside")
    func approaches() {
        for degrees in [-90.0, 0, 90] {
            let threat = ApproachThreat(
                trackID: UUID(), label: "car", timeToApproach: 2, missDistance: 0.5, distance: 6,
                bearing: RelativeBearing(degrees: degrees), speed: 3
            )
            for priority in [AnnouncementPriority.high, .critical] {
                let text = SpokenPhrasing.guidance(for: threat, priority: priority)
                #expect(endsWithAction(text), "\(degrees)° at \(priority): \(text)")
            }
        }
    }

    @Test("street signals end with what to do, and never call a crossing safe")
    func streetSignals() {
        for label in ["traffic light", "stop sign", "crosswalk"] {
            let text = StreetSignalAnnouncer.phrase(for: detection(label))
            #expect(endsWithAction(text), "\(label): \(text)")
            #expect(!text.lowercased().contains("safe"))
        }
    }

    @Test("road, water, rail and stairs from segmentation say what to do")
    func surfaceKinds() {
        for kind in [SurfaceKind.road, .stairs, .water, .rail] {
            let text = kind.warning ?? ""
            #expect(endsWithAction(text), "\(kind): \(text)")
        }
    }

    @Test("a warning names only what moves; anything that stays put is an obstacle")
    func genericNames() {
        #expect(SpokenPhrasing.warningName(for: detection("fire hydrant")) == "Obstacle")
        #expect(SpokenPhrasing.warningName(for: detection("chair")) == "Obstacle")
        #expect(SpokenPhrasing.warningName(for: detection("person")) == "Person")
        #expect(SpokenPhrasing.warningName(for: detection("car")) == "Car")
        #expect(SpokenPhrasing.warningName(for: detection("wall")) == "Wall")
    }
}

@Suite("An obstacle on screen has always been said, with the way round")
struct NothingIdentifiedWithoutGuidanceTests {
    private func object(at distance: Double, bearing: Double = 0, track: UUID, position: SIMD3<Float>) -> ObstacleAlertInput {
        ObstacleAlertInput(
            detection: Detection(
                trackID: track, label: "chair", confidence: 0.9, boundingBox: CGRect(x: 0.4, y: 0.4, width: 0.2, height: 0.3),
                distance: distance, bearing: RelativeBearing(degrees: bearing), origin: .geometric, isHazard: true,
                worldPosition: position
            ),
            isInPath: true
        )
    }

    @Test("while a warning waits on the speech budget, nothing is shown")
    func screenWaitsForVoice() {
        var announcer = ObstacleAnnouncer()
        let chair = object(at: 2, track: UUID(), position: [0, 0, -2])
        _ = announcer.announcements(for: [chair], hazards: [], at: 0)
        let events = announcer.announcements(for: [chair], hazards: [], at: 0.1)
        #expect(events.count == 1)
        #expect(announcer.currentWarning != nil)
        announcer.delivered([])  // held back by the speech budget
        #expect(announcer.currentWarning == nil)
        let retried = announcer.announcements(for: [chair], hazards: [], at: 0.15)
        announcer.delivered(retried)  // passed on this time
        #expect(retried.count == 1)
        #expect(announcer.currentWarning != nil)
    }

    @Test("the next obstacle right after one just passed is said, not mistaken for flicker")
    func nextObstacleIsNews() {
        var announcer = ObstacleAnnouncer()
        let left = PathAssessment(clearDirection: .left, sidestep: -0.7)
        let pole = object(at: 2, track: UUID(), position: [0, 0, -2])
        let bin = object(at: 2, track: UUID(), position: [0, 0, -5])
        var said: [String] = []
        for frame in 0 ..< 3 { said += announcer.announcements(for: [pole], hazards: [], path: left, at: Double(frame) * 0.1).filter { !$0.hapticOnly }.map(\.text) }
        for frame in 3 ..< 12 { said += announcer.announcements(for: [], hazards: [], at: Double(frame) * 0.1).filter { !$0.hapticOnly }.map(\.text) }
        for frame in 12 ..< 15 { said += announcer.announcements(for: [bin], hazards: [], path: left, at: Double(frame) * 0.1).filter { !$0.hapticOnly }.map(\.text) }
        #expect(said == ["Obstacle ahead. One step left.", "Obstacle ahead. One step left."])
    }

    @Test("the same obstacle back in view is said again when the way round is different now")
    func sameObstacleNewSide() {
        var announcer = ObstacleAnnouncer()
        let left = PathAssessment(clearDirection: .left, sidestep: -0.7)
        let right = PathAssessment(clearDirection: .right, sidestep: 0.7)
        let track = UUID()
        let pole = object(at: 2, track: track, position: [0, 0, -2])
        var said: [String] = []
        for frame in 0 ..< 3 { said += announcer.announcements(for: [pole], hazards: [], path: left, at: Double(frame) * 0.1).filter { !$0.hapticOnly }.map(\.text) }
        for frame in 3 ..< 60 { said += announcer.announcements(for: [], hazards: [], at: Double(frame) * 0.1).filter { !$0.hapticOnly }.map(\.text) }
        for frame in 60 ..< 80 { said += announcer.announcements(for: [pole], hazards: [], path: right, at: Double(frame) * 0.1).filter { !$0.hapticOnly }.map(\.text) }
        #expect(said.first == "Obstacle ahead. One step left.")
        #expect(said.last == "Obstacle ahead. One step right.")
    }

    @Test("the same obstacle back in view with the same way round is not said twice")
    func sameObstacleSameSideStaysQuiet() {
        var announcer = ObstacleAnnouncer()
        let left = PathAssessment(clearDirection: .left, sidestep: -0.7)
        let pole = object(at: 2, track: UUID(), position: [0, 0, -2])
        var said: [String] = []
        for frame in 0 ..< 3 { said += announcer.announcements(for: [pole], hazards: [], path: left, at: Double(frame) * 0.1).filter { !$0.hapticOnly }.map(\.text) }
        for frame in 3 ..< 60 { said += announcer.announcements(for: [], hazards: [], at: Double(frame) * 0.1).filter { !$0.hapticOnly }.map(\.text) }
        for frame in 60 ..< 63 { said += announcer.announcements(for: [pole], hazards: [], path: left, at: Double(frame) * 0.1).filter { !$0.hapticOnly }.map(\.text) }
        #expect(said == ["Obstacle ahead. One step left."])
        #expect(announcer.currentWarning?.advice == "One step left")
    }
}

@Suite("A path that stays blocked: each new obstacle is said")
struct BlockedStretchTests {
    private func object(_ label: String, at distance: Double, track: UUID, position: SIMD3<Float>) -> ObstacleAlertInput {
        ObstacleAlertInput(
            detection: Detection(
                trackID: track, label: label, confidence: 0.9, boundingBox: CGRect(x: 0.4, y: 0.4, width: 0.2, height: 0.3),
                distance: distance, bearing: .ahead, origin: .geometric, isHazard: true, worldPosition: position
            ),
            isInPath: true
        )
    }

    @Test("table, then a planter, then a pole, without the path ever clearing: three warnings")
    func plazaOfObstacles() {
        var announcer = ObstacleAnnouncer()
        let left = PathAssessment(clearDirection: .left, sidestep: -0.7)
        let table = object("dining table", at: 1, track: UUID(), position: [0, 0, -1])
        let planter = object("obstacle", at: 1, track: UUID(), position: [2, 0, -3])
        let pole = object("pole", at: 1, track: UUID(), position: [4, 0, -1])
        var said: [String] = []
        func walk(_ input: ObstacleAlertInput, from start: Int, to end: Int) {
            for frame in start ..< end {
                said += announcer.announcements(for: [input], hazards: [], path: left, at: Double(frame) * 0.1, isUserMoving: true)
                    .filter { !$0.hapticOnly }.map(\.text)
            }
        }
        walk(table, from: 0, to: 50)
        walk(planter, from: 50, to: 100)
        walk(pole, from: 100, to: 150)
        #expect(said.count == 3, "\(said)")
        #expect(said.allSatisfy { $0.hasPrefix("Stop.") && $0.hasSuffix("One step left.") })
    }

    @Test("two obstacles trading places every frame are not said every frame")
    func clutterDoesNotChatter() {
        var announcer = ObstacleAnnouncer()
        let left = PathAssessment(clearDirection: .left, sidestep: -0.7)
        let a = object("obstacle", at: 1, track: UUID(), position: [0, 0, -1])
        let b = object("obstacle", at: 1.05, track: UUID(), position: [1.5, 0, -1])
        var count = 0
        for frame in 0 ..< 60 {
            let input = frame % 2 == 0 ? a : b
            count += announcer.announcements(for: [input], hazards: [], path: left, at: Double(frame) * 0.1, isUserMoving: true)
                .filter { !$0.hapticOnly }.count
        }
        // 6 seconds: the first, then at most one per newObstacleInterval.
        #expect(count <= 3)
    }
}
