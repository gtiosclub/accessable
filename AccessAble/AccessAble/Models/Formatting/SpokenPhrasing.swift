import Foundation

/// Shared rules for turning numbers into speech so every subteam sounds the same.
enum SpokenPhrasing {
    /// Rounds to the nearest 0.5 m: "about 2 metres", "about 1.5 metres", "less than half a metre".
    static func distance(_ metres: Double, usesMetricUnits: Bool = true) -> String {
        let distance = usesMetricUnits ? metres : metres * 3.28084
        let rounded = (distance * 2).rounded() / 2
        
        if usesMetricUnits {
            if rounded < 0.5 { return "less than half a metre" }
            if rounded == 1 { return "about 1 metre" }
            let number = rounded == rounded.rounded() ? String(Int(rounded)) : String(format: "%.1f", rounded)
            return "about \(number) metres"
        }
        
        // Whole feet: half a foot is finer than the depth reading, and "6.5 feet" is not how
        // anyone says it.
        let feet = distance.rounded()
        if feet < 1 { return "less than a foot" }
        if feet == 1 { return "about 1 foot" }
        return "about \(Int(feet)) feet"
    }

    /// "2 metres" for a measurement, "about 2 metres" for an estimate (T33). The hedge is
    /// not politeness: a distance that may be out by half a metre must not be read out in
    /// the same words as one that cannot.
    static func hedgedDistance(_ metres: Double, accuracy: DistanceAccuracy?, usesMetricUnits: Bool = true) -> String {
        switch accuracy {
        case .measured, .none: shortDistance(metres, usesMetricUnits: usesMetricUnits)
        case .estimated: "about \(shortDistance(metres, usesMetricUnits: usesMetricUnits))"
        }
    }

    /// Short form for scene lists: "2 metres", "1.5 metres".
    static func shortDistance(_ metres: Double, usesMetricUnits: Bool = true) -> String {
        let distance = usesMetricUnits ? metres: metres * 3.28084
        let rounded = max((distance * 2).rounded() / 2, 0.5)
        
        if usesMetricUnits {
            if rounded == 1 { return "1 metre" }
            let number = rounded == rounded.rounded() ? String(Int(rounded)) : String(format: "%.1f", rounded)
            return "\(number) metres"
        }
        
        // Whole feet, as in `distance`.
        let feet = max(distance.rounded(), 1)
        if feet == 1 { return "1 foot" }
        return "\(Int(feet)) feet"
    }

    /// "12 o'clock" straight ahead, "3 o'clock" to the right: the clock face blind travellers
    /// learn in orientation and mobility training. Hours are 30 degrees.
    static func clock(_ bearing: RelativeBearing) -> String {
        let hour = (Int((bearing.degrees / 30).rounded()) % 12 + 12) % 12
        return "\(hour == 0 ? 12 : hour) o'clock"
    }

    static func direction(_ bearing: RelativeBearing) -> String {
        switch bearing.side {
        case .ahead: "ahead"
        case .slightlyLeft: "slightly left"
        case .slightlyRight: "slightly right"
        case .left: "on your left"
        case .right: "on your right"
        case .behind: "behind you"
        }
    }

    /// "Person 2 metres ahead." / "Chair on your left, 1 metre." — the Tier A sentence template.
    static func describe(_ detection: Detection, usesMetricUnits: Bool = true) -> String {
        let label = detection.label.prefix(1).uppercased() + detection.label.dropFirst()
        let side = detection.bearing.map { direction($0) } ?? "ahead"
        guard let distance = detection.distance else { return "\(label) \(side)." }
        if side == "ahead" {
            return "\(label) \(shortDistance(distance, usesMetricUnits: usesMetricUnits)) ahead."
        }
        return "\(label) \(side), \(shortDistance(distance, usesMetricUnits: usesMetricUnits))."
    }

    /// "A few people 3 metres ahead." / "About six people, 2 metres to 5 metres ahead,
    /// spread out." — one sentence for a group instead of one per person (T35).
    ///
    /// The count is deliberately approximate: people occlude one another, so the detector's
    /// number is a floor on the real one, and reading it out as exact would overstate what
    /// is known. The group's near edge is what gets the distance, since that is what the
    /// user reaches first.
    static func describe(_ crowd: CrowdRegion, usesMetricUnits: Bool = true) -> String {
        let size = crowdSize(crowd.count)
        let side = direction(crowd.bearing)
        let spread = crowd.isSpreadOut ? ", spread out" : ""
        if crowd.spansDistance {
            let range = "\(shortDistance(crowd.nearestDistance, usesMetricUnits: usesMetricUnits)) to \(shortDistance(crowd.farthestDistance, usesMetricUnits: usesMetricUnits))"
            return "\(size), \(range) \(side)\(spread)."
        }
        if side == "ahead" {
            return "\(size) \(shortDistance(crowd.nearestDistance, usesMetricUnits: usesMetricUnits)) ahead\(spread)."
        }
        return "\(size) \(side), \(shortDistance(crowd.nearestDistance, usesMetricUnits: usesMetricUnits))\(spread)."
    }

    /// "A few people" / "About six people" / "A large group" — a count the detector can
    /// actually support.
    static func crowdSize(_ count: Int) -> String {
        switch count {
        case ..<5: "A few people"
        case ..<10: "About \(count) people"
        default: "A large group"
        }
    }

    /// "Drop-off", "Step up"…
    static func name(of hazard: ElevationHazardType) -> String {
        switch hazard {
        case .stepUp: "Step up"
        case .stepDown: "Step down"
        case .dropOff: "Drop-off"
        case .stairsUp: "Stairs going up"
        case .stairsDown: "Stairs going down"
        case .unknown: "Uneven ground"
        }
    }

    // MARK: - Names in warnings

    /// Labels a warning keeps: things that move, where what they are changes what to do (a
    /// person may step aside, a car will not).
    static let movingLabels: Set<String> = [
        "person", "bicycle", "motorcycle", "car", "bus", "truck", "train", "scooter",
        "dog", "cat", "horse", "stroller", "wheelchair",
    ]

    /// Stationary things whose name changes what to do: stairs are climbed or gone down with
    /// a handrail, not stepped round.
    static let stairLabels: Set<String> = ["stairs", "stairway", "steps", "escalator"]

    /// What a warning calls something in the path. Anything that stays put is "Obstacle",
    /// unless its shape named it ("Wall", "Pole"): a model calls the same bollard a post one
    /// frame and a fire hydrant the next, and a wrong name makes a right warning sound wrong.
    /// The user needs to know that something is in the way and how to get round it.
    /// Descriptions the user asks for (Describe, Ask AI) still use the model's own label.
    static func warningName(for detection: Detection) -> String {
        let label = detection.label.lowercased()
        let name = movingLabels.contains(label) || Detection.genericLabels.contains(label) || stairLabels.contains(label)
            ? detection.label
            : Detection.obstacleLabel
        return name.prefix(1).uppercased() + name.dropFirst()
    }

    /// "Drop-off 2 metres ahead."
    static func describe(_ hazard: ElevationHazard, usesMetricUnits: Bool = true) -> String {
        "\(name(of: hazard.type)) \(shortDistance(Double(hazard.distance), usesMetricUnits: usesMetricUnits)) ahead."
    }

    // MARK: - Guidance (what the announcer says about the path)

    /// Spoken when the corridor has emptied after a warning.
    static let pathClear = "Path clear."

    /// Spoken once the user has followed "One step right" or "Turn left" far enough that the
    /// way ahead is open, so they don't have to guess when to stop.
    static let straightAhead = "Straight ahead now."

    /// How far one sidestep moves a walker, in metres; what "One step right" means.
    static let stepLength: Float = 0.5

    /// The sentence for something blocking the path, at the urgency of its distance band.
    /// Every one ends with what to do: a warning that only says something is there leaves the
    /// user standing in front of it.
    ///
    /// - normal: "Obstacle ahead, 3 metres. Keep left." — how far, and which way round.
    /// - high: "Wall ahead. Keep left."
    /// - critical: "Stop. One step left." — what to do, in as few words as possible; the
    ///   screen shows what it is.
    ///
    /// When nothing says which way round (no path plan, nothing beside it to judge by), the
    /// instruction is the safe default rather than nothing: slow down and step round it, or
    /// at "Stop", turn slowly to find a clear way. A person gets "let them pass": people
    /// usually step aside.
    ///
    /// Short on purpose: a warning is heard while walking, and the band already says how
    /// close. The place is always "ahead" because the thing is in the corridor; the side
    /// says which part of the corridor it occupies.
    ///
    /// `passSide` is the way round worked out from what the camera sees when the path plan
    /// has no answer (see `advice`).
    static func guidance(
        for detection: Detection, priority: AnnouncementPriority, path: PathAssessment?,
        passSide: PassSide = .unjudged, usesMetricUnits: Bool = true
    ) -> String {
        let name = warningName(for: detection)
        let place = placeInPath(detection.bearing)
        let isPerson = detection.label.lowercased() == "person"
        // Stairs the model saw before depth measured the flight: the way on is usually up or
        // down them, so the instruction is the handrail, not a way round.
        if stairLabels.contains(detection.label.lowercased()) {
            if priority == .critical { return "Stop. \(name) \(place). Find the edge and the handrail before going on." }
            let distance = detection.distance.map {
                ", " + hedgedDistance($0, accuracy: detection.distanceAccuracy, usesMetricUnits: usesMetricUnits)
            } ?? ""
            return "\(name) \(place)\(priority == .normal ? distance : ""). Slow down and find the handrail."
        }
        if priority == .critical {
            if let advice = advice(for: path, bearing: detection.bearing, critical: true, passSide: passSide) {
                return "Stop. \(advice)"
            }
            return "Stop. \(name) \(place). \(isPerson ? waitForPerson : findClearWay)"
        }
        var sentences: [String] = []
        if priority == .normal, let distance = detection.distance {
            sentences.append("\(name) \(place), \(hedgedDistance(distance, accuracy: detection.distanceAccuracy, usesMetricUnits: usesMetricUnits)).")
        } else {
            sentences.append("\(name) \(place).")
        }
        // Every band says which way round when it can: the first warning is the one that
        // leaves time to step aside. Without a way round, the safe default.
        let fallback = path?.clearDirection == .blocked ? noWayRoundYet : isPerson ? slowForPerson : stepRound
        sentences.append(advice(for: path, bearing: detection.bearing, critical: false, passSide: passSide) ?? fallback)
        return sentences.joined(separator: " ")
    }

    /// The instruction when nothing says which way round, before "Stop".
    static let stepRound = "Slow down and step round it."
    /// The same at "Stop": too close to step round blind, so look for the way first.
    static let findClearWay = "Turn slowly to find a clear way."
    /// A person ahead, short of "Stop": most people step aside for someone coming.
    static let slowForPerson = "Slow down and let them pass."
    /// A person right in front.
    static let waitForPerson = "Wait for them to move."
    /// The way ahead is blocked and no side is open yet, short of "Stop".
    static let noWayRoundYet = "No clear path. Slow down and turn slowly to find one."

    /// "Car approaching from your right. Wait for it to pass." / "Stop. Bicycle from your
    /// left. Stay still until it passes." (T34)
    ///
    /// Where it is coming *from* rather than where it is, which is what the listener needs:
    /// a static obstacle is somewhere to be avoided, while an approaching one is a direction
    /// to turn away from. Something coming straight at the user is stepped away from; anything
    /// else is waited for, because stepping sideways can step into its path.
    static func guidance(for threat: ApproachThreat, priority: AnnouncementPriority) -> String {
        let name = threat.label.prefix(1).uppercased() + threat.label.dropFirst()
        let side = approachSide(threat.bearing)
        let headOn = threat.bearing.side == .ahead
        if priority == .critical {
            return "Stop. \(name) \(side). \(headOn ? "Step to one side." : "Stay still until it passes.")"
        }
        return "\(name) approaching \(side). \(headOn ? "Keep to one side." : "Wait for it to pass.")"
    }

    /// "from your left" / "from behind" / "ahead" — the direction an approach is coming from.
    static func approachSide(_ bearing: RelativeBearing) -> String {
        switch bearing.side {
        case .slightlyLeft, .left: "from your left"
        case .slightlyRight, .right: "from your right"
        case .behind: "from behind"
        case .ahead: "ahead"
        }
    }

    /// "Step down ahead, 2 metres. Slow down and find the edge." / "Stop. Drop-off ahead.
    /// Step back and go round it." Always with what to do about it.
    static func guidance(for hazard: ElevationHazard, priority: AnnouncementPriority, usesMetricUnits: Bool = true) -> String {
        let name = name(of: hazard.type)
        if priority == .critical {
            let action = switch hazard.type {
            case .stairsDown: "Find the edge and the handrail before going on."
            case .stairsUp: "Find the first step and the handrail."
            case .dropOff: "Step back and go round it."
            case .stepDown: "Find the edge before stepping down."
            case .stepUp: "Find the step before going on."
            case .unknown: "Check the ground ahead before going on."
            }
            return "Stop. \(name) ahead. \(action)"
        }
        let action = switch hazard.type {
        case .stairsDown: "Slow down and find the handrail."
        case .stairsUp: "Slow down and find the first step."
        case .dropOff: "Slow down and keep back from the edge."
        case .stepDown: "Slow down and find the edge."
        case .stepUp: "Slow down and step up."
        case .unknown: "Slow down and check the ground."
        }
        return "\(name) ahead, \(shortDistance(Double(hazard.distance), usesMetricUnits: usesMetricUnits)). \(action)"
    }

    /// "One step left." / "Bear right, 2 o'clock." / "Keep right." / "Turn left to get round
    /// it." / "Narrow gap ahead." — what to do about what is in the way. A gap that was seen is
    /// a number of steps, or a clock direction when it is too far to the side to step to; a
    /// turn means nothing passable is in view and that side has more room. It says "to get
    /// round it" so it can't be taken for a route turn from Maps ("Turn left onto…").
    ///
    /// Without a path plan (no LiDAR, or the map hasn't seen enough yet), or when the plan sees
    /// the corridor open past it, `passSide` says which way round: worked out by
    /// `ObstacleAnnouncer` from what else the camera sees, Maps' next turn and anything
    /// approaching. Something on the right means keep left; something dead ahead goes round
    /// on the route's side when that side is free; `.judged(nil)` means neither side is open,
    /// and nothing is said. Unjudged, the object's own side is used, and something dead
    /// ahead gets no advice.
    /// nil when there is nothing to add.
    static func advice(
        for path: PathAssessment?, bearing: RelativeBearing?, critical: Bool, passSide: PassSide = .unjudged
    ) -> String? {
        let seen = switch passSide {
        case .unjudged: awayFrom(bearing)
        case .judged(let side): side.map(keep)
        }
        guard let path else { return seen }
        switch path.clearDirection {
        case .left, .right:
            return sidestep(path.sidestep, ahead: path.blockedDistance, side: path.clearDirection == .left ? "left" : "right")
        case .blocked:
            if let turn = path.turn { return turn == .left ? "Turn left to get round it." : "Turn right to get round it." }
            // Short of "Stop", nil: no way round is known, and `guidance` adds the default.
            return critical ? "No clear path. Turn around slowly." : nil
        case .ahead:
            if path.isNarrow { return "Narrow gap ahead. Go straight, slowly." }
            if let sidestep = path.sidestep, abs(sidestep) >= 0.15 {
                return sidestep < 0 ? "Keep left." : "Keep right."
            }
            return seen
        }
    }

    /// The way round an obstacle, as the camera judged it.
    enum PassSide: Equatable, Sendable {
        /// Not worked out: the obstacle's own side decides.
        case unjudged
        /// Worked out; nil when neither side is open.
        case judged(TurnSide?)
    }

    static func keep(_ side: TurnSide) -> String { side == .left ? "Keep left." : "Keep right." }

    /// "Keep left." for something on the right, and the other way round; nil when it is
    /// straight ahead or the side isn't known.
    private static func awayFrom(_ bearing: RelativeBearing?) -> String? {
        switch bearing?.side {
        case .slightlyRight, .right: "Keep left."
        case .slightlyLeft, .left: "Keep right."
        default: nil
        }
    }

    /// "One step right." for up to three steps; beyond that a clock direction, which blind
    /// travellers learn in orientation and mobility training: "Bear right, 2 o'clock".
    static func sidestep(_ offset: Float?, ahead: Float?, side: String) -> String {
        // The same words as every other way round, so the user hears one instruction, not two.
        guard let offset = offset.map(abs), offset > 0 else { return "Keep \(side)." }
        let steps = max(1, Int((offset / stepLength).rounded()))
        if steps <= 3 {
            let count = ["One", "Two", "Three"][steps - 1]
            return "\(count) step\(steps == 1 ? "" : "s") \(side)."
        }
        // Too far to sidestep: walk towards it instead. The angle is to the gap at the
        // obstacle's distance, as clock hours of 30 degrees.
        let degrees = atan2(offset, max(ahead ?? 2, 0.5)) * 180 / .pi
        let hours = min(max(Int((degrees / 30).rounded()), 1), 3)
        return "Bear \(side), \(side == "right" ? hours : 12 - hours) o'clock."
    }

    /// Where in the corridor something is: "ahead", "ahead on your left", "ahead on your right".
    static func placeInPath(_ bearing: RelativeBearing?) -> String {
        switch bearing?.side {
        case .slightlyLeft, .left: "ahead on your left"
        case .slightlyRight, .right: "ahead on your right"
        case .behind: "behind you"
        default: "ahead"
        }
    }
}
