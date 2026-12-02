import Foundation
import Testing
@testable import AccessAble

struct GuidanceRecoveryTests {
    @Test(.timeLimit(.minutes(1)))
    func aStopIsAnnouncedAndRestartedOnce() async throws {
        let guidance = FakeGuidance()
        let sink = RecordingSink()
        let recovery = GuidanceRecovery(offGrace: .zero)
        recovery.hold(guidance, announcements: sink)
        try await guidance.waitForSubscribers(1)

        guidance.send(.stopped(reason: "Tracking could not be recovered."))
        // failing again before it ever ran is not retried
        guidance.send(.interrupted)
        guidance.send(.stopped(reason: "Tracking could not be recovered."))
        guidance.send(.running)
        await sink.waitFor("camera-on")

        #expect(guidance.restartCount == 1)
        // off when it stopped; the second stop came while already off
        #expect(sink.keys == ["camera-off", "camera-on"])
        recovery.release()
    }

    @Test(.timeLimit(.minutes(1)))
    func runningAgainAllowsTheNextRestart() async throws {
        let guidance = FakeGuidance()
        let sink = RecordingSink()
        let recovery = GuidanceRecovery(offGrace: .zero)
        recovery.hold(guidance, announcements: sink)
        try await guidance.waitForSubscribers(1)

        guidance.send(.stopped(reason: "first"))
        guidance.send(.running)
        guidance.send(.stopped(reason: "second"))
        guidance.send(.running)
        await sink.waitFor("camera-on")
        await sink.waitFor("camera-on")

        #expect(guidance.restartCount == 2)
        recovery.release()
    }

    // "Camera off." already said it; a failed restart adds no second message
    @Test(.timeLimit(.minutes(1)))
    func aFailedRestartSaysCameraOffOnce() async throws {
        let guidance = FakeGuidance(restartFails: true)
        let sink = RecordingSink()
        let recovery = GuidanceRecovery(offGrace: .zero)
        recovery.hold(guidance, announcements: sink)
        try await guidance.waitForSubscribers(1)

        guidance.send(.stopped(reason: "Tracking could not be recovered."))
        for await _ in guidance.restarts { break }
        await sink.waitFor("camera-off")

        #expect(sink.keys == ["camera-off"])
        recovery.release()
    }

    // An interruption is "Camera off." then "Camera on." once tracking works: the timeout
    // in between restarts quietly instead of announcing a failure.
    @Test(.timeLimit(.minutes(1)))
    func anInterruptionIsOffThenOn() async throws {
        let guidance = FakeGuidance()
        let sink = RecordingSink()
        let recovery = GuidanceRecovery(offGrace: .zero)
        recovery.hold(guidance, announcements: sink)
        try await guidance.waitForSubscribers(1)

        guidance.send(.interrupted)
        guidance.send(.recovering)
        guidance.send(.stopped(reason: "Tracking could not be recovered."))
        guidance.send(.running)
        await sink.waitFor("camera-on")

        #expect(guidance.restartCount == 1)
        #expect(sink.keys == ["camera-off", "camera-on"])
        #expect(sink.texts == ["Camera off.", "Camera on."])
        recovery.release()
    }

    // A video call borrowing the camera isn't announced, going or coming back
    @Test(.timeLimit(.minutes(1)))
    func aCallTakingTheCameraIsSilent() async throws {
        let guidance = FakeGuidance()
        let sink = RecordingSink()
        let recovery = GuidanceRecovery(offGrace: .zero)
        recovery.hold(guidance, announcements: sink)
        try await guidance.waitForSubscribers(1)

        guidance.send(.lentToCall)
        guidance.send(.running)
        // then a real interruption is announced as usual
        guidance.send(.interrupted)
        await sink.waitFor("camera-off")

        #expect(sink.keys == ["camera-off"])
        #expect(guidance.restartCount == 0)
        recovery.release()
    }

    // Failing to come back after a call is news, since the call's pause wasn't announced
    @Test(.timeLimit(.minutes(1)))
    func notComingBackAfterACallSaysCameraOff() async throws {
        let guidance = FakeGuidance()
        let sink = RecordingSink()
        let recovery = GuidanceRecovery(offGrace: .zero)
        recovery.hold(guidance, announcements: sink)
        try await guidance.waitForSubscribers(1)

        guidance.send(.lentToCall)
        guidance.send(.stopped(reason: "No camera."))
        await sink.waitFor("camera-off")
        for await _ in guidance.restarts { break }

        #expect(sink.keys == ["camera-off"])
        #expect(guidance.restartCount == 1)
        recovery.release()
    }

    // a stop already there when the watch starts isn't news
    @Test(.timeLimit(.minutes(1)))
    func theStatusAtTheStartIsNotAChange() async throws {
        let guidance = FakeGuidance()
        guidance.send(.stopped(reason: "earlier"))
        let sink = RecordingSink()
        let recovery = GuidanceRecovery(offGrace: .zero)
        recovery.hold(guidance, announcements: sink)
        try await guidance.waitForSubscribers(1)

        guidance.send(.running)
        await sink.waitFor("camera-on")

        #expect(guidance.restartCount == 0)
        #expect(sink.keys == ["camera-on"])
        recovery.release()
    }

    @Test(.timeLimit(.minutes(1)))
    func holdersShareOneWatchUntilTheLastLetsGo() async throws {
        let guidance = FakeGuidance()
        let sink = RecordingSink()
        let recovery = GuidanceRecovery(offGrace: .zero)
        recovery.hold(guidance, announcements: sink)
        recovery.hold(guidance, announcements: sink)
        try await guidance.waitForSubscribers(1)

        recovery.release()
        guidance.send(.stopped(reason: "Tracking could not be recovered."))
        for await _ in guidance.restarts { break }
        #expect(guidance.restartCount == 1)
        #expect(sink.keys == ["camera-off"])

        recovery.release()
        try await guidance.waitForSubscribers(0)
    }

    @Test(.timeLimit(.minutes(1)))
    func afterTheLastReleaseAStopDoesNothing() async throws {
        let guidance = FakeGuidance()
        let sink = RecordingSink()
        let recovery = GuidanceRecovery(offGrace: .zero)
        recovery.hold(guidance, announcements: sink)
        try await guidance.waitForSubscribers(1)

        recovery.release()
        try await guidance.waitForSubscribers(0)
        guidance.send(.stopped(reason: "Tracking could not be recovered."))

        #expect(guidance.restartCount == 0)
        #expect(sink.keys.isEmpty)
    }

    // ARKit losing the camera for a moment and getting it back says nothing either way
    @Test(.timeLimit(.minutes(1)))
    func aBriefDropoutIsSilent() async throws {
        let guidance = FakeGuidance()
        let sink = RecordingSink()
        let recovery = GuidanceRecovery(offGrace: .seconds(1))
        recovery.hold(guidance, announcements: sink)
        try await guidance.waitForSubscribers(1)

        guidance.send(.interrupted)
        guidance.send(.recovering)
        guidance.send(.running)
        try await Task.sleep(for: .seconds(1.5))

        #expect(sink.keys.isEmpty)
        recovery.release()
    }

    // staying off past the grace is said, and so is coming back
    @Test(.timeLimit(.minutes(1)))
    func aLongDropoutIsOffThenOn() async throws {
        let guidance = FakeGuidance()
        let sink = RecordingSink()
        let recovery = GuidanceRecovery(offGrace: .milliseconds(200))
        recovery.hold(guidance, announcements: sink)
        try await guidance.waitForSubscribers(1)

        guidance.send(.interrupted)
        await sink.waitFor("camera-off")
        guidance.send(.recovering)
        guidance.send(.running)
        await sink.waitFor("camera-on")

        #expect(sink.keys == ["camera-off", "camera-on"])
        recovery.release()
    }

    @Test
    func anExtraReleaseIsIgnored() async throws {
        let guidance = FakeGuidance()
        let recovery = GuidanceRecovery(offGrace: .zero)
        recovery.release()
        recovery.hold(guidance, announcements: RecordingSink())
        try await guidance.waitForSubscribers(1)

        recovery.release()
        try await guidance.waitForSubscribers(0)
    }
}

/// The camera screen's side: it keeps the screen awake itself and leaves restarts to the shared recovery.
@MainActor
struct GuidanceStatusMonitorTests {
    @Test(.timeLimit(.minutes(1)))
    func theCameraScreenAloneStillRestartsOnce() async throws {
        let guidance = FakeGuidance()
        let sink = RecordingSink()
        let monitor = GuidanceStatusMonitor(recovery: GuidanceRecovery(offGrace: .zero), announcements: sink)
        monitor.watch(guidance)
        // the monitor's own subscription and the recovery's
        try await guidance.waitForSubscribers(2)

        guidance.send(.stopped(reason: "Tracking could not be recovered."))
        guidance.send(.running)
        await sink.waitFor("camera-on")

        #expect(guidance.restartCount == 1)
        #expect(sink.keys == ["camera-off", "camera-on"])
        monitor.stop()
        try await guidance.waitForSubscribers(0)
    }

    // watching again replaces the subscription without taking a second hold
    @Test(.timeLimit(.minutes(1)))
    func watchingAgainKeepsOneHold() async throws {
        let guidance = FakeGuidance()
        let sink = RecordingSink()
        let recovery = GuidanceRecovery(offGrace: .zero)
        // the trip's hold, so the recovery is watching throughout
        recovery.hold(guidance, announcements: sink)
        try await guidance.waitForSubscribers(1)
        let monitor = GuidanceStatusMonitor(recovery: recovery, announcements: sink)
        monitor.watch(guidance)
        monitor.watch(guidance)

        monitor.stop()
        recovery.release()
        try await guidance.waitForSubscribers(0)
    }
}
