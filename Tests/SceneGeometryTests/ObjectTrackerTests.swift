import CoreGraphics
import Foundation
import Testing
@testable import SceneGeometry

@Suite("T15 — object tracking")
struct ObjectTrackerTests {
    private func detection(_ label: String, _ box: CGRect, at position: SIMD3<Float>? = nil) -> Detection {
        Detection(label: label, confidence: 0.9, boundingBox: box, origin: .model, isHazard: false, worldPosition: position)
    }

    private let box = CGRect(x: 0.4, y: 0.2, width: 0.2, height: 0.5)

    /// Feeds the same detections for `frames` frames, 0.1 s apart from `start`, and returns the
    /// last frame's output.
    @discardableResult
    private func feed(
        _ tracker: inout ObjectTracker, _ detections: [Detection], frames: Int, from start: TimeInterval = 100
    ) -> [Detection] {
        var output: [Detection] = []
        for frame in 0 ..< frames { output = tracker.update(detections, at: start + Double(frame) * 0.1) }
        return output
    }

    @Test("a chair is believed on its third sighting, not before")
    func confirmsAfterThreeFrames() {
        var tracker = ObjectTracker()
        #expect(feed(&tracker, [detection("chair", box)], frames: 2).isEmpty)
        #expect(tracker.update([detection("chair", box)], at: 100.2).map(\.label) == ["chair"])
    }

    @Test("people and vehicles, the commonest false alarms, need a fourth sighting")
    func cautiousLabelsNeedFour() {
        var tracker = ObjectTracker()
        #expect(feed(&tracker, [detection("person", box)], frames: 3).isEmpty)
        #expect(tracker.update([detection("person", box)], at: 100.3).count == 1)
    }

    @Test("three sightings in five frames is enough, even with gaps between them")
    func confirmsThreeOfFive() {
        var tracker = ObjectTracker()
        #expect(tracker.update([detection("chair", box)], at: 100).isEmpty)
        #expect(tracker.update([], at: 100.1).isEmpty)
        #expect(tracker.update([detection("chair", box)], at: 100.2).isEmpty)
        #expect(tracker.update([], at: 100.3).isEmpty)
        #expect(tracker.update([detection("chair", box)], at: 100.4).count == 1)
    }

    @Test("a single frame of a wrong detection is never passed on")
    func singleFrameIsDropped() {
        var tracker = ObjectTracker()
        #expect(tracker.update([detection("car", box)], at: 100).isEmpty)
        #expect(feed(&tracker, [], frames: 10, from: 100.1).isEmpty)
    }

    @Test("an overlapping same-label detection keeps its ID once confirmed")
    func keepsID() throws {
        var tracker = ObjectTracker()
        let first = try #require(feed(&tracker, [detection("person", box)], frames: 4).first)
        let moved = box.offsetBy(dx: 0.02, dy: 0)
        let second = try #require(tracker.update([detection("person", moved)], at: 100.4).first)

        #expect(first.trackID != nil)
        #expect(second.trackID == first.trackID)
    }

    @Test("a different label on a loosely overlapping box is a different object")
    func looseOverlapKeepsLabelsApart() throws {
        var tracker = ObjectTracker()
        let chair = try #require(feed(&tracker, [detection("chair", box)], frames: 3).first)
        // IoU about 0.43: enough for the same label, not for a different one.
        let shifted = box.offsetBy(dx: 0.08, dy: 0)
        let bench = feed(&tracker, [detection("bench", shifted)], frames: 3, from: 100.3)
        #expect(bench.first?.trackID != chair.trackID)
    }

    @Test("a label the model flips to once can't rename the object; a steady new one can")
    func labelsAreVoted() throws {
        var tracker = ObjectTracker()
        let chair = try #require(feed(&tracker, [detection("chair", box)], frames: 3).first)

        let flipped = try #require(tracker.update([detection("bench", box)], at: 100.3).first)
        #expect(flipped.trackID == chair.trackID)
        #expect(flipped.label == "chair")

        // Now seen as a bench more often than as a chair.
        let renamed = try #require(feed(&tracker, [detection("bench", box)], frames: 3, from: 100.4).first)
        #expect(renamed.trackID == chair.trackID)
        #expect(renamed.label == "bench")
    }

    @Test("a fused chair that drops back to a plain obstacle stays the same chair")
    func genericObstacleLabelIsCompatible() throws {
        var tracker = ObjectTracker()
        let chair = try #require(feed(&tracker, [detection("chair", box)], frames: 3).first)
        let unlabelled = try #require(tracker.update([detection(Detection.obstacleLabel, box)], at: 100.3).first)

        #expect(unlabelled.trackID == chair.trackID)
        #expect(unlabelled.label == "chair")
    }

    @Test("boxes that don't overlap start a new track, even at threshold zero")
    func lowOverlapCreatesNewTrack() throws {
        var tracker = ObjectTracker()
        tracker.minimumIoU = 0
        let first = try #require(feed(&tracker, [detection("chair", CGRect(x: 0, y: 0, width: 0.2, height: 0.2))], frames: 3).first)
        let far = CGRect(x: 0.7, y: 0.7, width: 0.2, height: 0.2)
        let second = feed(&tracker, [detection("chair", far)], frames: 3, from: 100.3)

        #expect(second.first?.trackID != first.trackID)
    }

    @Test("turning the phone moves the box, not the object: the world position keeps the track")
    func matchesByWorldPosition() throws {
        var tracker = ObjectTracker()
        let place = SIMD3<Float>(1, 0, -2)
        let first = try #require(feed(&tracker, [detection("chair", box, at: place)], frames: 3).first)
        let elsewhere = CGRect(x: 0.0, y: 0.2, width: 0.2, height: 0.5)
        let turned = try #require(tracker.update([detection("chair", elsewhere, at: place + [0.2, 0, 0])], at: 100.3).first)

        #expect(turned.trackID == first.trackID)
    }

    @Test("multiple objects match one-to-one and keep their input order")
    func matchesMultipleObjects() {
        var tracker = ObjectTracker()
        let left = CGRect(x: 0.1, y: 0.1, width: 0.2, height: 0.2)
        let right = CGRect(x: 0.6, y: 0.1, width: 0.2, height: 0.2)
        let initial = feed(&tracker, [detection("chair", left), detection("chair", right)], frames: 3)
        let updated = tracker.update([
            detection("chair", right.offsetBy(dx: 0.02, dy: 0)),
            detection("chair", left.offsetBy(dx: 0.02, dy: 0)),
        ], at: 100.3)

        #expect(initial.count == 2)
        #expect(updated[0].trackID == initial[1].trackID)
        #expect(updated[1].trackID == initial[0].trackID)
    }

    @Test("a confirmed track survives a short gap but expires after confirmedMaximumAge")
    func expiresByAge() throws {
        var tracker = ObjectTracker()
        tracker.confirmedMaximumAge = 1.0
        let original = try #require(feed(&tracker, [detection("chair", box)], frames: 3).first?.trackID)

        #expect(tracker.update([], at: 100.8).isEmpty)
        #expect(tracker.activeTrackIDs.contains(original))
        let recovered = try #require(tracker.update([detection("chair", box)], at: 101.0).first)
        #expect(recovered.trackID == original)

        // Frames keep coming, with nothing in them.
        for frame in 1 ... 15 { _ = tracker.update([], at: 101.0 + Double(frame) * 0.1) }
        #expect(!tracker.activeTrackIDs.contains(original))
        #expect(tracker.update([detection("chair", box)], at: 102.6).isEmpty)
    }

    @Test("an unconfirmed track is forgotten after maximumAge")
    func unconfirmedExpiresSooner() {
        var tracker = ObjectTracker()
        tracker.maximumAge = 0.5
        _ = tracker.update([detection("chair", box)], at: 100)
        for frame in 1 ... 7 { _ = tracker.update([], at: 100 + Double(frame) * 0.1) }
        #expect(tracker.activeTrackIDs.isEmpty)
    }
}
