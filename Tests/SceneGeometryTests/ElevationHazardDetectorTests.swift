import Foundation
import Testing
@testable import SceneGeometry

@Suite("T12 — curbs, drop-offs and elevation changes")
struct ElevationHazardDetectorTests {
    @Test("the task sheet's 18 cm drop")
    func sheetExample() throws {
        let samples = [
            GroundSample(forwardDistance: 0.5, height: 0.00),
            GroundSample(forwardDistance: 1.0, height: 0.01),
            GroundSample(forwardDistance: 1.5, height: 0.00),
            GroundSample(forwardDistance: 2.0, height: -0.18),
        ]

        let hazards = detectElevationHazards(samples: samples)

        #expect(hazards.count == 1)
        let hazard = try #require(hazards.first)
        #expect(hazard.type == .stepDown)
        #expect(abs(hazard.heightChange + 0.18) < 0.01)
        // 1.5 m, not the 2.0 m of the sheet's own worked example: 1.5 m is the last
        // distance the ground was confirmed level, and the edge is somewhere after it.
        // Announcing the near side is the only safe rounding direction for a blind user.
        #expect(abs(hazard.distance - 1.5) < 0.01)
        // The 1 cm wobble at 1.0 m is noise, and does not become a hazard of its own.
    }

    @Test("a 60 cm fall is a drop-off, not a step")
    func dropOff() throws {
        let samples = groundProfile(from: 0.2, to: 3.0) { $0 < 2.0 ? 0 : -0.6 }

        let hazards = detectElevationHazards(samples: samples)

        #expect(hazards.count == 1)
        let hazard = try #require(hazards.first)
        #expect(hazard.type == .dropOff)
        #expect(abs(hazard.heightChange + 0.6) < 0.02)
        #expect(abs(hazard.distance - 1.95) < 0.2)
    }

    @Test("a 15 cm rise is a step up")
    func stepUp() throws {
        let samples = groundProfile(from: 0.2, to: 3.0) { $0 < 1.5 ? 0 : 0.15 }

        let hazards = detectElevationHazards(samples: samples)

        #expect(hazards.count == 1)
        let hazard = try #require(hazards.first)
        #expect(hazard.type == .stepUp)
        #expect(abs(hazard.heightChange - 0.15) < 0.02)
    }

    @Test("a low 10 cm kerb is still found")
    func lowCurb() throws {
        let samples = groundProfile(from: 0.2, to: 2.0) { $0 < 1.0 ? 0 : 0.10 }

        let hazard = try #require(detectElevationHazards(samples: samples).first)
        #expect(hazard.type == .stepUp)
        #expect(abs(hazard.heightChange - 0.10) < 0.02)
    }

    @Test("6 cm is inside raw LiDAR's frame-to-frame noise, and not a kerb")
    func sixCentimetresIsNoise() {
        let samples = groundProfile(from: 0.2, to: 2.0) { $0 < 1.0 ? 0 : 0.06 }
        #expect(detectElevationHazards(samples: samples).isEmpty)
    }

    @Test("a change the bins either side don't keep is one noisy bin, not a step")
    func needsNextBinToAgree() {
        var tuning = ElevationTuning.default
        tuning.smoothingWindow = 1
        // One 10 cm bin down 12 cm, then straight back: shorter than a kerb is wide.
        let samples = groundProfile(from: 0.2, to: 2.0) { (1.0 ..< 1.1).contains($0) ? -0.12 : 0 }
        #expect(detectElevationHazards(samples: samples, tuning: tuning).filter { $0.type != .unknown }.isEmpty)
    }

    @Test("a 1:12 ramp is not a hazard")
    func rampIsNotAStep() {
        // Rises 25 cm over 3 m — more total height than the drop-off above, but spread
        // out. Height alone would flag it; the slope test is what doesn't.
        let samples = groundProfile(from: 0.2, to: 3.2) { ($0 - 0.2) / 12 }

        #expect(detectElevationHazards(samples: samples).isEmpty)
    }

    @Test("a flight of stairs reports every riser")
    func staircase() {
        let samples = groundProfile(from: 0.2, to: 1.8) { distance in
            guard distance >= 0.5 else { return 0 }
            return min(0.68, 0.17 * (((distance - 0.5) / 0.3).rounded(.down) + 1))
        }

        let hazards = detectElevationHazards(samples: samples)

        #expect(hazards.count == 4)
        #expect(hazards.allSatisfy { $0.type == .stepUp })
        #expect(hazards.allSatisfy { abs($0.heightChange - 0.17) < 0.02 })
    }

    @Test("a low object on the ground — up and back down within a stride — is not a step")
    func bumpIsNotAStep() {
        // Flat, then a 0.12 m rise at 1.5 m that falls back at 1.9 m, then flat.
        let samples = stride(from: Float(0.5), through: 3.5, by: 0.1).map { distance in
            GroundSample(forwardDistance: distance, height: (1.5 ..< 1.9).contains(distance) ? 0.12 : 0)
        }
        #expect(detectElevationHazards(samples: samples).isEmpty)
    }

    @Test("a rise that stays up is a kerb, not a bump")
    func longRiseIsAKerb() {
        let samples = stride(from: Float(0.5), through: 3.5, by: 0.1).map { distance in
            GroundSample(forwardDistance: distance, height: distance >= 1.5 ? 0.12 : 0)
        }
        #expect(detectElevationHazards(samples: samples).map(\.type) == [.stepUp])
    }

    @Test("a single depth spike does not invent a step")
    func noiseSpikeRejected() {
        let samples = groundProfile(from: 0.2, to: 2.0) { _ in 0 }
            .map { abs($0.forwardDistance - 1.0) < 0.001
                ? GroundSample(forwardDistance: $0.forwardDistance, height: 0.3)
                : $0
            }

        #expect(detectElevationHazards(samples: samples).isEmpty)
    }

    @Test("a hole in coverage is reported as unknown, not guessed at")
    func interiorGap() throws {
        let samples = groundProfile(from: 0.2, to: 1.0) { _ in 0 }
            + groundProfile(from: 2.0, to: 3.0) { _ in 0 }

        let hazards = detectElevationHazards(samples: samples)

        #expect(hazards.count == 1)
        let hazard = try #require(hazards.first)
        #expect(hazard.type == .unknown)
        #expect(hazard.heightChange == 0)
        #expect(abs(hazard.distance - 1.0) < 0.1)
    }

    @Test("a real edge hides the ground just past it: lower ground across the hole is a drop-off")
    func occludedDropOff() throws {
        // Camera 1.3 m up, edge at 2 m, 60 cm drop: the ray grazing the edge lands at about
        // 2.9 m, so the sensor returns nothing between the two.
        let samples = groundProfile(from: 0.5, to: 2.0) { _ in 0 }
            + groundProfile(from: 2.9, to: 4.0) { _ in -0.6 }

        let hazards = detectElevationHazards(samples: samples)

        #expect(hazards.count == 1)
        let hazard = try #require(hazards.first)
        #expect(hazard.type == .dropOff)
        #expect(abs(hazard.heightChange + 0.6) < 0.02)
        // The near side: the last place the ground was confirmed.
        #expect(abs(hazard.distance - 2.0) < 0.1)
    }

    @Test("a smaller fall across a hole is a step down")
    func occludedStepDown() throws {
        let samples = groundProfile(from: 0.5, to: 2.0) { _ in 0 }
            + groundProfile(from: 2.5, to: 4.0) { _ in -0.15 }

        let hazard = try #require(detectElevationHazards(samples: samples).first)
        #expect(hazard.type == .stepDown)
    }

    @Test("a few centimetres across a hole is still only a hole")
    func noisyGapStaysUnknown() throws {
        let samples = groundProfile(from: 0.5, to: 1.5) { _ in 0 }
            + groundProfile(from: 2.5, to: 4.0) { _ in -0.04 }

        let hazard = try #require(detectElevationHazards(samples: samples).first)
        #expect(hazard.type == .unknown)
        #expect(hazard.heightChange == 0)
    }

    @Test("a fall across a hole beyond 3 m is only a hole: far LiDAR returns are too noisy to call")
    func farGapStaysUnknown() throws {
        let samples = groundProfile(from: 0.5, to: 3.4) { _ in 0 }
            + groundProfile(from: 4.0, to: 4.8) { _ in -0.4 }

        let hazard = try #require(detectElevationHazards(samples: samples).first)
        #expect(hazard.type == .unknown)
    }

    @Test("one stray patch of lower ground past a hole is not believed")
    func thinGapStaysUnknown() throws {
        let samples = groundProfile(from: 0.5, to: 1.5) { _ in 0 }
            + groundProfile(from: 2.0, to: 2.1) { _ in -0.4 }

        let hazard = try #require(detectElevationHazards(samples: samples).first)
        #expect(hazard.type == .unknown)
    }

    @Test("higher ground across a hole is not guessed at")
    func riseAcrossGapStaysUnknown() throws {
        let samples = groundProfile(from: 0.5, to: 1.5) { _ in 0 }
            + groundProfile(from: 2.5, to: 4.0) { _ in 0.2 }

        let hazard = try #require(detectElevationHazards(samples: samples).first)
        #expect(hazard.type == .unknown)
    }

    @Test("coverage that simply stops is a drop-off")
    func trailingCliff() throws {
        // The real signature of a kerb edge: nothing past it reflects anything back.
        var tuning = ElevationTuning.default
        tuning.expectedMaxDistance = 4.0
        let samples = groundProfile(from: 0.2, to: 2.0) { _ in 0 }

        let hazards = detectElevationHazards(samples: samples, tuning: tuning)

        #expect(hazards.count == 1)
        let hazard = try #require(hazards.first)
        #expect(hazard.type == .dropOff)
        // 0 because the depth of the drop is exactly what the sensor could not see.
        #expect(hazard.heightChange == 0)
        #expect(abs(hazard.distance - 2.0) < 0.1)
    }

    @Test("without a sensor range, a short profile is not assumed to be a cliff")
    func noRangeMeansNoTrailingGuess() {
        #expect(detectElevationHazards(samples: groundProfile(from: 0.2, to: 2.0) { _ in 0 }).isEmpty)
    }

    @Test("too little data yields nothing")
    func insufficientSamples() {
        #expect(detectElevationHazards(samples: []).isEmpty)
        #expect(detectElevationHazards(samples: [GroundSample(forwardDistance: 1, height: 0)]).isEmpty)
    }

    @Test("non-finite samples are dropped, not propagated")
    func nonFiniteSamples() throws {
        var samples = groundProfile(from: 0.2, to: 3.0) { $0 < 1.5 ? 0 : -0.3 }
        samples.append(GroundSample(forwardDistance: .nan, height: 0))
        samples.append(GroundSample(forwardDistance: 1.0, height: .infinity))

        let hazards = detectElevationHazards(samples: samples)

        #expect(hazards.count == 1)
        #expect(try #require(hazards.first).type == .dropOff)
    }

    @Test("samples arriving out of order are sorted first")
    func unorderedInput() throws {
        let ordered = groundProfile(from: 0.2, to: 3.0) { $0 < 1.5 ? 0 : -0.18 }

        let fromShuffled = detectElevationHazards(samples: ordered.reversed())
        let fromOrdered = detectElevationHazards(samples: ordered)

        #expect(fromShuffled == fromOrdered)
        #expect(try #require(fromOrdered.first).type == .stepDown)
    }

    @Test("detected drop-offs take the urgent announcement path over ordinary steps")
    func detectedDropOffUrgency() throws {
        let dropProfile = groundProfile(from: 0.2, to: 2.0) { $0 < 0.9 ? 0 : -0.40 }
        let stepProfile = groundProfile(from: 0.2, to: 2.0) { $0 < 0.9 ? 0 : -0.12 }
        let drop = try #require(detectElevationHazards(samples: dropProfile).first)
        let step = try #require(detectElevationHazards(samples: stepProfile).first)
        #expect(drop.type == .dropOff)
        #expect(step.type == .stepDown)

        var dropAnnouncer = ObstacleAnnouncer()
        var stepAnnouncer = ObstacleAnnouncer()
        let dropEvents = (0 ..< 3).flatMap {
            dropAnnouncer.announcements(for: [], hazards: [drop], at: Double($0) * 0.1)
        }
        let stepEvents = (0 ..< 3).flatMap {
            stepAnnouncer.announcements(for: [], hazards: [step], at: Double($0) * 0.1)
        }

        #expect(try #require(dropEvents.first).priority == .critical)
        #expect(try #require(stepEvents.first).priority == .high)
    }
}
