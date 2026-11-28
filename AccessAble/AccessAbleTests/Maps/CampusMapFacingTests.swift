import Foundation
import Testing
@testable import AccessAble

struct CampusMapFacingTests {
    private let now = Date(timeIntervalSince1970: 1_000)

    private func facing(true trueHeading: Double = 90, magnetic: Double = 85, accuracy: Double = 10,
                        age: TimeInterval = 0) -> Double? {
        CampusMap.fallbackFacing(trueHeading: trueHeading, magneticHeading: magnetic, accuracy: accuracy,
                                 timestamp: now.addingTimeInterval(-age), now: now)
    }

    @Test
    func aFreshPreciseReadingFacesTrueNorthWhenKnown() {
        #expect(facing() == 90)
        #expect(facing(true: -1) == 85)
    }

    @Test
    func anInvalidReadingHasNoFacing() {
        #expect(facing(accuracy: -1) == nil)
    }

    @Test
    func aReadingRougherThanTheTripTrustsHasNoFacing() {
        #expect(facing(accuracy: HeadingEstimator.maximumCompassError) == 90)
        #expect(facing(accuracy: HeadingEstimator.maximumCompassError + 1) == nil)
    }

    // MapKit stops sending headings once its camera stops following; the last one would freeze the arrow
    @Test
    func aReadingOlderThanASampleCountsForHasNoFacing() {
        #expect(facing(age: HeadingEstimator.maximumSampleAge) == 90)
        #expect(facing(age: HeadingEstimator.maximumSampleAge + 1) == nil)
    }
}
