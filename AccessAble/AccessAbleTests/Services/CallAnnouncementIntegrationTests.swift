import Foundation
import Testing
@testable import AccessAble

@MainActor
struct CallAnnouncementIntegrationTests {
    /// During a call nothing but the call's prompts gets through, whatever the obstacle setting
    /// says, and repeating the last announcement can't bring a muted one back. After the call,
    /// guidance is delivered again.
    @Test func duringACallOnlyCallPromptsGetThroughAndRepeatCannotBypassIt() async throws {
        let settings = CallerSettings()
        settings.preferences.criticalObstacleAlerts = true
        let engine = AnnouncementEngine(speech: SpeechOutput(), haptics: CallPolicyTestHaptics(), callSettings: settings)
        var profile = GuidanceProfile.blind
        profile.channels = [.haptics]
        await engine.updateProfile(profile)

        // Before the call, a turn is said, so it is the one repeat would bring back.
        let before = engine.deliveredEvents()
        let turn = AnnouncementEvent(category: .maneuver, priority: .high, text: "turn", source: .navigation)
        await engine.submit(turn)
        #expect(try await first(before).id == turn.id)

        await engine.setInCall(true)
        let during = engine.deliveredEvents()
        await engine.submit(warning("on"))
        await engine.submit(AnnouncementEvent(category: .maneuver, priority: .high, text: "another turn", source: .navigation))
        await engine.repeatLast()
        let prompt = AnnouncementEvent(category: .system, priority: .high, text: "Call ended.", source: .userInteraction,
                                       isCallAnnouncement: true)
        await engine.submit(prompt)
        #expect(try await first(during).id == prompt.id)

        await engine.setInCall(false)
        let after = engine.deliveredEvents()
        let next = AnnouncementEvent(category: .maneuver, priority: .high, text: "a third turn", source: .navigation)
        await engine.submit(next)
        #expect(try await first(after).id == next.id)
        await engine.pause()
    }

    private func warning(_ key: String) -> AnnouncementEvent {
        AnnouncementEvent(category: .hazard, priority: .critical, text: key, haptic: .stop,
                          source: .obstacleDetection, dedupKey: key)
    }

    private func first(_ stream: AsyncStream<AnnouncementEvent>) async throws -> AnnouncementEvent {
        try await withThrowingTaskGroup(of: AnnouncementEvent.self) { group in
            group.addTask { for await event in stream { return event }; throw CallSessionError.notConfigured }
            group.addTask { try await Task.sleep(for: .seconds(2)); throw CallSessionError.notConfigured }
            defer { group.cancelAll() }
            guard let value = try await group.next() else { throw CallSessionError.notConfigured }
            return value
        }
    }
}
private actor CallPolicyTestHaptics: HapticRendering {
    func play(_ id: HapticID, intensity: Float) async {}
    func stop() async {}
}
