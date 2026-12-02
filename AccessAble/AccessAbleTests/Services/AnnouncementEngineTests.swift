import AVFoundation
import Foundation
import Testing
@testable import AccessAble

private actor RecordingHaptics: HapticRendering {
    private(set) var played: [(id: HapticID, intensity: Float)] = []
    private(set) var stops = 0

    func play(_ id: HapticID, intensity: Float) async { played.append((id, intensity)) }
    func stop() async { stops += 1 }
}

/// Holds the engine on its first haptic until opened, so that later events queue behind it.
private actor GatedHaptics: HapticRendering {
    private var isOpen = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    func play(_ id: HapticID, intensity: Float) async {
        guard !isOpen else { return }
        await withCheckedContinuation { waiting.append($0) }
    }

    func stop() async {}

    func open() {
        isOpen = true
        for continuation in waiting { continuation.resume() }
        waiting = []
    }
}

/// Haptics only, so the tests stay silent and don't wait on speech.
@MainActor
struct AnnouncementEngineTests {
    private func makeEngine(_ haptics: some HapticRendering) async -> AnnouncementEngine {
        let engine = AnnouncementEngine(speech: SpeechOutput(), haptics: haptics)
        var profile = GuidanceProfile.blind
        profile.channels = [.haptics]
        await engine.updateProfile(profile)
        return engine
    }

    /// Submits an event and waits until the engine has finished rendering it.
    private func deliver(_ event: AnnouncementEvent, to engine: AnnouncementEngine) async {
        let delivered = engine.deliveredEvents()
        await engine.submit(event)
        for await _ in delivered { break }
        // Delivery is announced just before the haptic is rendered.
        try? await Task.sleep(for: .milliseconds(100))
    }

    private func warning(_ haptic: HapticID?, distance: Double? = nil, key: String) -> AnnouncementEvent {
        AnnouncementEvent(
            category: .hazard, priority: .critical, text: key, haptic: haptic,
            distance: distance, source: .obstacleDetection, dedupKey: key
        )
    }

    /// A report question waits for this before listening for the answer.
    @Test
    func aDeliveredEventIsReportedFinished() async {
        let engine = await makeEngine(RecordingHaptics())
        let finished = engine.finishedEvents()
        let event = warning(nil, key: "said")

        await engine.submit(event)

        for await end in finished {
            #expect(end == FinishedAnnouncement(id: event.id, wasInterrupted: false, isIdle: true))
            break
        }
    }

    @Test
    func aWarningPlaysItsHapticScaledByDistance() async throws {
        let haptics = RecordingHaptics()
        let engine = await makeEngine(haptics)

        await deliver(warning(.stop, distance: 0.5, key: "near"), to: engine)
        await deliver(warning(.stop, distance: 5, key: "far"), to: engine)

        let played = await haptics.played
        #expect(played.map(\.id) == [.stop, .stop])
        #expect(abs(played[0].intensity - 1.0) < 0.001)
        #expect(abs(played[1].intensity - 0.45) < 0.001)
    }

    @Test
    func pathClearStopsAStillLoopingWarning() async {
        let haptics = RecordingHaptics()
        let engine = await makeEngine(haptics)

        await deliver(warning(.stop, key: "stop"), to: engine)
        #expect(await haptics.stops == 0)
        await deliver(warning(nil, key: "clear"), to: engine)
        #expect(await haptics.stops == 1)
    }

    @Test
    func aSilentNonHazardEventLeavesAWarningAlone() async {
        let haptics = RecordingHaptics()
        let engine = await makeEngine(haptics)

        await deliver(
            AnnouncementEvent(category: .maneuver, priority: .high, text: "Turn left soon", source: .navigation),
            to: engine
        )
        #expect(await haptics.stops == 0)
    }

    @Test
    func pausingStopsHaptics() async {
        let haptics = RecordingHaptics()
        let engine = await makeEngine(haptics)

        await engine.pause()
        #expect(await haptics.stops == 1)
    }

    /// Submits the events in order and returns the first one the engine delivers.
    private func firstDelivered(of events: [AnnouncementEvent], by engine: AnnouncementEngine) async -> AnnouncementEvent? {
        let delivered = engine.deliveredEvents()
        for event in events { await engine.submit(event) }
        for await event in delivered { return event }
        return nil
    }

    private func ordinary(_ key: String) -> AnnouncementEvent {
        AnnouncementEvent(category: .landmark, priority: .high, text: key, source: .navigation, dedupKey: key)
    }

    private func maneuver(_ key: String) -> AnnouncementEvent {
        AnnouncementEvent(category: .maneuver, priority: .high, text: key, source: .navigation, dedupKey: key)
    }

    /// The volunteer is talking: turns, warnings (critical ones too) and everything else are
    /// dropped, and only the call's own prompts get through.
    @Test
    func duringACallOnlyCallPromptsAreDelivered() async {
        let engine = await makeEngine(RecordingHaptics())
        await engine.setInCall(true)

        let callPrompt = AnnouncementEvent(
            category: .system, priority: .high, text: "Call ended.", source: .userInteraction, isCallAnnouncement: true
        )
        // Queued first, any of these would be delivered before the prompt if it were kept.
        let first = await firstDelivered(
            of: [ordinary("Bench ahead"), maneuver("Turn left"), warning(nil, key: "Step down"), callPrompt], by: engine
        )
        #expect(first?.id == callPrompt.id)
    }

    // An obstacle warning is said once and goes stale fast; behind a turn it could expire unsaid.
    @Test(.timeLimit(.minutes(1)))
    func aHazardGoesAheadOfATurnQueuedAtTheSamePriority() async {
        let haptics = GatedHaptics()
        let engine = await makeEngine(haptics)
        var delivered = engine.deliveredEvents().makeAsyncIterator()
        // Something is being rendered, so what comes next has to queue.
        await engine.submit(AnnouncementEvent(category: .landmark, priority: .high, text: "busy",
                                              haptic: .attention, source: .navigation))
        _ = await delivered.next()

        let turn = maneuver("Turn left onto Ferst Drive")
        let wall = AnnouncementEvent(
            category: .hazard, priority: .high, text: "Wall ahead.", source: .obstacleDetection, dedupKey: "path-wall-0"
        )
        await engine.submit(turn)
        await engine.submit(wall)
        await haptics.open()

        #expect(await delivered.next()?.id == wall.id)
        #expect(await delivered.next()?.id == turn.id)
    }

    // Everything is queued: a "Stop" goes first, but what was waiting is still said after it.
    @Test(.timeLimit(.minutes(1)))
    func aStopDoesNotDropWhatIsWaiting() async {
        let haptics = GatedHaptics()
        let engine = await makeEngine(haptics)
        var delivered = engine.deliveredEvents().makeAsyncIterator()
        let turn = AnnouncementEvent(category: .maneuver, priority: .high, text: "Turn left soon",
                                     haptic: .turnLeft, source: .navigation, dedupKey: "turn")
        await engine.submit(turn)
        _ = await delivered.next()

        let cafe = AnnouncementEvent(category: .landmark, priority: .normal, text: "Cafe on your right",
                                     source: .navigation, dedupKey: "cafe")
        let stop = warning(.stop, key: "Stop. Keep right.")
        await engine.submit(cafe)
        await engine.submit(stop)
        await haptics.open()

        // The turn isn't cut off and said again: the Stop follows it, then the cafe that waited.
        #expect(await delivered.next()?.id == stop.id)
        #expect(await delivered.next()?.id == cafe.id)
    }

    // A turn being said is finished, not cut off, and the warning follows it.
    @Test(.timeLimit(.minutes(1)))
    func aWarningNeverCutsOffATurn() async {
        let haptics = GatedHaptics()
        let engine = await makeEngine(haptics)
        var delivered = engine.deliveredEvents().makeAsyncIterator()
        var finished = engine.finishedEvents().makeAsyncIterator()
        let turn = AnnouncementEvent(category: .maneuver, priority: .high, text: "Turn left onto Ferst Drive",
                                     haptic: .turnLeft, source: .navigation, dedupKey: "turn")
        await engine.submit(turn)
        _ = await delivered.next()

        let pole = AnnouncementEvent(category: .hazard, priority: .high, text: "Pole ahead. Keep left.",
                                     source: .obstacleDetection, dedupKey: "path-pole-0")
        await engine.submit(pole)
        await haptics.open()
        #expect(await finished.next() == FinishedAnnouncement(id: turn.id, wasInterrupted: false, isIdle: false))

        #expect(await delivered.next()?.id == pole.id)
    }

    // A warning outlives its own short lifetime while it waits for a sentence to end.
    @Test(.timeLimit(.minutes(1)))
    func aWaitingWarningIsStillSaidAfterALongSentence() async throws {
        let haptics = GatedHaptics()
        let engine = await makeEngine(haptics)
        var delivered = engine.deliveredEvents().makeAsyncIterator()
        await engine.submit(AnnouncementEvent(category: .maneuver, priority: .high, text: "Starting directions",
                                              haptic: .turnLeft, source: .navigation))
        _ = await delivered.next()
        let pole = AnnouncementEvent(category: .hazard, priority: .high, text: "Pole ahead.",
                                     source: .obstacleDetection, expiresAt: .now.addingTimeInterval(3), dedupKey: "path-pole-0")
        await engine.submit(pole)
        try await Task.sleep(for: .milliseconds(3300))
        await haptics.open()
        #expect(await delivered.next()?.id == pole.id)
    }

    // Warning after warning must not keep the directions from being said; "Stop" still goes first.
    @Test(.timeLimit(.minutes(1)))
    func directionsTakeTurnsWithWarnings() async {
        let haptics = GatedHaptics()
        let engine = await makeEngine(haptics)
        var delivered = engine.deliveredEvents().makeAsyncIterator()
        await engine.submit(warning(.obstacleNear, key: "busy"))
        _ = await delivered.next()
        let turn = AnnouncementEvent(category: .maneuver, priority: .normal, text: "In 50 feet, turn left", source: .navigation)
        let pole = AnnouncementEvent(category: .hazard, priority: .high, text: "Pole ahead.", source: .obstacleDetection)
        let stop = warning(nil, key: "Stop.")
        await engine.submit(turn)
        await engine.submit(pole)
        await engine.submit(stop)
        await haptics.open()
        #expect(await delivered.next()?.id == stop.id)
        #expect(await delivered.next()?.id == turn.id)
        #expect(await delivered.next()?.id == pole.id)
    }

    // The path cleared while its warning waited, so the warning is no longer true.
    @Test(.timeLimit(.minutes(1)))
    func aClearedPathDropsItsWaitingWarning() async {
        let haptics = GatedHaptics()
        let engine = await makeEngine(haptics)
        var delivered = engine.deliveredEvents().makeAsyncIterator()
        await engine.submit(AnnouncementEvent(category: .maneuver, priority: .high, text: "Starting directions",
                                              haptic: .turnLeft, source: .navigation))
        _ = await delivered.next()
        await engine.submit(AnnouncementEvent(category: .hazard, priority: .high, text: "Pole ahead.",
                                              source: .obstacleDetection, dedupKey: "path-pole-0"))
        let clear = AnnouncementEvent(category: .hazard, priority: .normal, text: "Path clear.",
                                      source: .obstacleDetection, dedupKey: "path-clear", hapticOnly: true)
        await engine.submit(clear)
        await haptics.open()
        #expect(await delivered.next()?.id == clear.id)
    }

    // The audio session being switched off mid-sentence must not leave everything after it unsaid.
    @Test(.timeLimit(.minutes(1)))
    func speechCutByTheSystemDoesNotBlockTheQueue() async throws {
        let engine = AnnouncementEngine(speech: SpeechOutput(), haptics: RecordingHaptics())
        var finished = engine.finishedEvents().makeAsyncIterator()
        let first = AnnouncementEvent(category: .maneuver, priority: .high, text: "Starting directions to the library, about two hundred metres.", source: .navigation)
        let second = AnnouncementEvent(category: .hazard, priority: .high, text: "Person ahead.", source: .obstacleDetection)
        await engine.submit(first)
        try await Task.sleep(for: .seconds(1))
        await engine.submit(second)
        try? AVAudioSession.sharedInstance().setActive(false)
        #expect(await finished.next()?.id == first.id)
        #expect(await finished.next()?.id == second.id)
    }

    @Test
    func afterACallOrdinaryEventsAreDeliveredAgain() async {
        let engine = await makeEngine(RecordingHaptics())
        await engine.setInCall(true)
        await engine.setInCall(false)

        let landmark = ordinary("Bench ahead")
        let first = await firstDelivered(of: [landmark, maneuver("Turn left")], by: engine)
        #expect(first?.id == landmark.id)
    }
}
