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
        let flight = StairFlight(hazard: ElevationHazard(type: .stairsDown, distance: 1.0, heightChange: -0.85), span: 1.0 ... 1.9)

        let merged = mergingStairs(flight, into: [kerb] + risers)
        #expect(merged.map(\.type) == [ElevationHazardType.stepDown, .stairsDown])
        #expect(mergingStairs(nil, into: risers) == risers)
    }

    @Test("a drop-off past a flight is never merged away, nor a step the other way")
    func mergingKeepsWhatIsNotARiser() {
        let flight = StairFlight(hazard: ElevationHazard(type: .stairsUp, distance: 1.0, heightChange: 0.85), span: 1.0 ... 2.2)
        let edge = ElevationHazard(type: .dropOff, distance: 3.5, heightChange: -0.4)
        let stepDown = ElevationHazard(type: .stepDown, distance: 1.5, heightChange: -0.12)
        let riser = ElevationHazard(type: .stepUp, distance: 1.3, heightChange: 0.17)
        let past = ElevationHazard(type: .stepUp, distance: 3.0, heightChange: 0.12)

        let merged = mergingStairs(flight, into: [riser, stepDown, past, edge])
        #expect(merged.map(\.type) == [ElevationHazardType.stairsUp, .stepDown, .stepUp, .dropOff])
    }

    @Test("a flight going up is found from a profile tall enough to hold it")
    func stairsUpThroughTheProfiler() throws {
        // Five 17 cm risers on 28 cm treads from 1 m: 85 cm up, past the 30 cm ground limit.
        let floor = Plane3D(normal: [0, 1, 0], point: [0, -1.4, 0])
        let corridor = WalkingCorridor(origin: .zero, forward: [0, 0, -1], right: [1, 0, 0], width: 1, maxDistance: 4)
        var points: [SIMD3<Float>] = []
        for z in stride(from: Float(0.5), through: 3.5, by: 0.02) {
            let step = z < 1 ? 0 : min(Int((z - 1) / 0.28) + 1, 5)
            for x in stride(from: Float(-0.25), through: 0.25, by: 0.05) {
                points.append([x, -1.4 + Float(step) * 0.17, -z])
            }
        }
        #expect(detectStairFlight(samples: groundProfile(points: points, floor: floor, corridor: corridor)) == nil)
        let flight = try #require(detectStairFlight(samples: groundProfile(points: points, floor: floor, corridor: corridor, tuning: .stairs)))
        #expect(flight.hazard.type == .stairsUp)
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

    @Test("a person seen only above a table is warned about where LiDAR measures them")
    func partlyHiddenPersonKeepsDepth() {
        #expect(judgeDepth(1.0, label: "person", sizeRange: personRange) == .useDepth)
    }

    @Test("a person far beyond what their box allows is not a person")
    func impossibleSizeIsRejected() {
        #expect(judgeDepth(12, label: "person", sizeRange: personRange) == .reject)
    }

    @Test("a vehicle too big for its class is still a vehicle; furniture is never judged")
    func onlyPeopleAreRejected() {
        #expect(judgeDepth(12, label: "car", sizeRange: personRange) == .useDepth)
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

@Suite("Review fixes: nothing detected and left unsaid")
struct DetectedButUnsaidTests {
    private func input(
        _ label: String, at distance: Double, bearing: Double = 0, track: UUID? = UUID(),
        position: SIMD3<Float>? = nil, origin: Detection.Origin = .model
    ) -> ObstacleAlertInput {
        ObstacleAlertInput(
            detection: Detection(
                trackID: track, label: label, confidence: 0.9, boundingBox: CGRect(x: 0.4, y: 0.4, width: 0.2, height: 0.3),
                distance: distance, bearing: RelativeBearing(degrees: bearing), origin: origin, isHazard: true,
                worldPosition: position ?? [0, 0, -Float(distance)]
            ),
            isInPath: true
        )
    }

    private let mapClear = BlockedAhead(distance: nil, position: nil)

    @Test("a chair the model sees in the path is said even when the map hasn't marked it")
    func recognizedObjectOverridesClearMap() {
        var announcer = ObstacleAnnouncer()
        let chair = input("chair", at: 2)
        let events = (0 ..< 3).flatMap {
            announcer.announcements(for: [chair], hazards: [], blockedAhead: mapClear, at: Double($0) * 0.1)
        }
        #expect(events.count == 1)
    }

    @Test("a shape-only obstacle the map doesn't confirm is still left to the map")
    func geometricSpeckleStaysFiltered() {
        var announcer = ObstacleAnnouncer()
        let speckle = input(Detection.obstacleLabel, at: 2, origin: .geometric)
        let events = (0 ..< 3).flatMap {
            announcer.announcements(for: [speckle], hazards: [], blockedAhead: mapClear, at: Double($0) * 0.1)
        }
        #expect(events.isEmpty)
    }

    @Test("turning the phone at the same wall does not make it a new obstacle")
    func sweepingAWallIsOneWall() {
        var announcer = ObstacleAnnouncer()
        var said = 0
        for frame in 0 ..< 100 {
            // A wall 2 m ahead: the map's blocked point slides along it as the phone sweeps 30°
            // each way, and the wall stays inside the Stop band.
            let angle = sin(Double(frame) / 10) * 0.5
            let point = SIMD3<Float>(Float(sin(angle)) * 2, 0, -Float(cos(angle)) * 2)
            said += announcer.announcements(
                for: [], hazards: [], blockedAhead: BlockedAhead(distance: 2.0, position: point),
                at: Double(frame) * 0.1, isUserMoving: true
            ).filter { !$0.hapticOnly }.count
        }
        #expect(said == 1)
    }

    @Test("a way round that flips for a moment is not said; one that holds is")
    func sideFlipNeedsToHold() {
        var announcer = ObstacleAnnouncer()
        let track = UUID()
        var said: [String] = []
        for frame in 0 ..< 80 {
            // Ahead of a pole whose bearing jitters across the middle for 4 s, then settles left.
            let bearing: Double = frame < 40 ? (frame % 2 == 0 ? 4 : -4) : 8
            said += announcer.announcements(for: [input("pole", at: 2, bearing: bearing, track: track, position: [0, 0, -2])],
                                            hazards: [], at: Double(frame) * 0.1)
                .filter { !$0.hapticOnly }.map(\.text)
        }
        #expect(said.count <= 2, "\(said)")
    }

    @Test("the outline stays on what was said while a new obstacle waits its turn")
    func outlineFollowsSpeech() throws {
        var announcer = ObstacleAnnouncer()
        let table = UUID()
        for frame in 0 ..< 3 {
            _ = announcer.announcements(for: [input("table", at: 1, track: table, position: [0, 0, -1])], hazards: [], at: Double(frame) * 0.1)
        }
        #expect(announcer.currentWarning?.trackID == table)
        // A planter 2 m further on takes over within the 3 s new-obstacle interval: not yet said.
        _ = announcer.announcements(for: [input("obstacle", at: 1, track: UUID(), position: [2, 0, -3])], hazards: [], at: 0.5)
        #expect(announcer.currentWarning?.trackID == table)
    }

    @Test("a frame the stair detector misses doesn't let 'Step down' through after the flight")
    func stairsHoldBackTheirRisers() {
        var announcer = ObstacleAnnouncer()
        let flight = ElevationHazard(type: .stairsDown, distance: 2.5, heightChange: -0.85)
        let riser = ElevationHazard(type: .stepDown, distance: 2.5, heightChange: -0.17)
        var texts: [String] = []
        for frame in 0 ..< 20 {
            let hazards = frame % 4 == 3 ? [riser] : [flight]
            texts += announcer.announcements(for: [], hazards: hazards, at: Double(frame) * 0.1).map(\.text)
        }
        #expect(!texts.contains { $0.hasPrefix("Step down") }, "\(texts)")
        #expect(texts.contains { $0.contains("Stairs going down") })
    }

    @Test("stairs the model names are called stairs, with the handrail")
    func modelStairsKeepTheirName() {
        let stairs = Detection(label: "stairs", confidence: 0.9, boundingBox: CGRect(x: 0.4, y: 0.4, width: 0.2, height: 0.3),
                               distance: 3, bearing: .ahead, origin: .model, isHazard: true)
        #expect(SpokenPhrasing.warningName(for: stairs) == "Stairs")
        #expect(SpokenPhrasing.guidance(for: stairs, priority: .high, path: nil).hasSuffix("Slow down and find the handrail."))
        #expect(SpokenPhrasing.guidance(for: stairs, priority: .critical, path: nil)
            == "Stop. Stairs ahead. Find the edge and the handrail before going on.")
    }
}

@Suite("Review fixes: tracker and depth")
struct TrackerAndDepthFixTests {
    private func detection(_ label: String, at distance: Double, origin: Detection.Origin = .model) -> Detection {
        Detection(label: label, confidence: 0.9, boundingBox: CGRect(x: 0.4, y: 0.3, width: 0.2, height: 0.4),
                  distance: distance, origin: origin, isHazard: true)
    }

    @Test("something within 1.5 m, or found by depth alone, is passed on the first frame")
    func nearAndGeometricPassAtOnce() {
        var tracker = ObjectTracker()
        #expect(tracker.update([detection("chair", at: 1.0)], at: 0).count == 1)
        var other = ObjectTracker()
        #expect(other.update([detection(Detection.obstacleLabel, at: 3, origin: .geometric)], at: 0).count == 1)
        var far = ObjectTracker()
        #expect(far.update([detection("chair", at: 3)], at: 0).isEmpty)
    }

    @Test("on a phone running at one frame a second, a chair is still confirmed")
    func slowFramesStillConfirm() {
        var tracker = ObjectTracker()
        var output: [Detection] = []
        for frame in 0 ..< 4 { output = tracker.update([detection("chair", at: 3)], at: Double(frame)) }
        #expect(output.count == 1)
    }

    @Test("smoothed depth is kept only where this frame's depth agrees")
    func smoothedTrailIsDropped() {
        let raw = DepthMap(width: 3, height: 1, values: [2.0, 2.0, 1.2])
        let smoothed = DepthMap(width: 3, height: 1, values: [2.02, 1.5, 1.25])
        let kept = smoothed.agreeing(with: raw)
        #expect(kept[0, 0] == 2.02)
        #expect(kept[1, 0] == nil)
        #expect(kept[2, 0] == 1.25)
    }
}

@Suite("Passive verbosity: the first warning heard still says what to do")
struct PassiveVerbosityTests {
    @Test("a far warning the engine won't speak is undone, so the nearer one is a sentence, not a buzz")
    func farWarningRefusedThenSpoken() throws {
        var announcer = ObstacleAnnouncer()
        announcer.alertFilter = AlertFilter(minimumDanger: .medium, maximumDistance: 4)
        var profile = GuidanceProfile.blind
        profile.verbosity = .passive
        var budget = SpeechBudget()
        let track = UUID()
        var heard: [AnnouncementEvent] = []
        for frame in 0 ..< 60 {
            let distance = 3.8 - Double(frame) * 0.05
            let chair = ObstacleAlertInput(
                detection: Detection(
                    trackID: track, label: "chair", confidence: 0.9, boundingBox: CGRect(x: 0.4, y: 0.4, width: 0.2, height: 0.3),
                    distance: distance, bearing: .ahead, origin: .model, isHazard: true, worldPosition: [0, 0, -Float(distance)]
                ),
                isInPath: true
            )
            // As ScenePerception does: what the engine won't speak isn't passed on.
            let events = announcer.announcements(for: [chair], hazards: [], at: Double(frame) * 0.1, isUserMoving: true)
                .filter(profile.allows)
            let passed = budget.admit(events, at: Double(frame) * 0.1)
            announcer.delivered(passed)
            heard += passed
        }
        let first = try #require(heard.first)
        #expect(!first.hapticOnly)
        #expect(first.priority >= .high)
        // The obstacle and what to do about it: "Obstacle ahead. Keep right."
        #expect(first.text.split(separator: ".").count >= 2, "\(first.text)")
    }
}
