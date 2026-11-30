import Foundation
 
actor AnnouncementEngine: AnnouncementEngineProtocol {
    private nonisolated let delivered = Broadcaster<AnnouncementEvent>()
    private nonisolated let finished = Broadcaster<FinishedAnnouncement>()
    private let speech: SpeechOutput
    private let haptics: any HapticRendering
    private let callSettings: CallerSettings
 
    private var profile: GuidanceProfile = .default
    private var isPaused = false
    private var isInCall = false
    private var queue: [AnnouncementEvent] = []
    private var isDraining = false
    private var current: AnnouncementEvent?
    /// The current event's speech was stopped for another or a pause.
    private var isCurrentInterrupted = false
    private var last: AnnouncementEvent?
    private var recentKeys: [String: Date] = [:]
 
    private let dedupWindow: TimeInterval = 4
    private let defaultStaleness: TimeInterval = 5
 
    init(speech: SpeechOutput, haptics: any HapticRendering, callSettings: CallerSettings = CallerSettings()) {
        self.speech = speech
        self.haptics = haptics
        self.callSettings = callSettings
    }
 
    // AnnouncementEngineProtocol

    func submit(_ event: AnnouncementEvent) async {
        guard !isPaused, profile.allows(event), !event.isExpired(), allowedNow(event), !isDuplicate(event) else { return }
        await enqueue(event)
    }
 
    nonisolated func deliveredEvents() -> AsyncStream<AnnouncementEvent> {
        delivered.stream(bufferingPolicy: .bufferingNewest(8))
    }

    nonisolated func finishedEvents() -> AsyncStream<FinishedAnnouncement> {
        finished.stream(bufferingPolicy: .bufferingNewest(8))
    }

    // Explicit repeat skips dedup but still respects pause, profile and call safety settings.
    func repeatLast() async {
        guard let last, !isPaused, profile.allows(last), allowedNow(last) else { return }
        await enqueue(AnnouncementEvent(
            category: last.category, priority: max(last.priority, .high), text: last.text,
            distance: last.distance, bearing: last.bearing, source: last.source,
            isCallAnnouncement: last.isCallAnnouncement
        ))
    }
 
    func pause() async {
        isPaused = true
        queue.removeAll()
        if current != nil { isCurrentInterrupted = true }
        await speech.stop()
        await haptics.stop()
    }
 
    func resume() async { isPaused = false }
 
    func updateProfile(_ profile: GuidanceProfile) async { self.profile = profile }
 
    func setInCall(_ inCall: Bool) async {
        isInCall = inCall
        await speech.setInCall(inCall)
        if inCall {
            queue.removeAll { !allowedNow($0) }
            if let current, !allowedNow(current) { await speech.stop(); await haptics.stop() }
        }
    }

    private func allowedNow(_ event: AnnouncementEvent) -> Bool {
        CallAnnouncementPolicy.allows(event, duringCall: isInCall, preferences: callSettings.preferences)
    }
    // Queue
 
    private func enqueue(_ event: AnnouncementEvent) async {
        if event.priority == .critical {
            queue.removeAll { $0.priority <= .normal }
        }
        // Urgency first. A hazard goes ahead of anything else as urgent (a turn, a system
        // message): obstacle warnings are short-lived and said once, so waiting behind a
        // sentence can mean never being said at all. Only then, among events of the same
        // urgency and kind, a topic the user asked to hear first goes ahead (T50).
        let isHazard = event.category == .hazard
        let preferred = profile.prefersFirst(event)
        let index = queue.firstIndex { queued in
            if queued.priority != event.priority { return queued.priority < event.priority }
            let queuedIsHazard = queued.category == .hazard
            if isHazard != queuedIsHazard { return isHazard }
            return preferred && !profile.prefersFirst(queued)
        } ?? queue.endIndex
        queue.insert(event, at: index)
 
        if event.priority == .critical, let current, current.priority < .critical {
            isCurrentInterrupted = true
            await speech.stop() // drain() moves on to the critical event right away
        }
        if !isDraining {
            isDraining = true
            Task { await drain() } // don't make the producer wait for speech to finish
        }
    }
 
    private func drain() async {
        while let event = nextFreshEvent() {
            current = event
            isCurrentInterrupted = false
            last = event
            delivered.send(event)
            let buzzes = event.haptic != nil && profile.channels.contains(.haptics)
            if let haptic = event.haptic, buzzes {
                await haptics.play(haptic, intensity: profile.hapticIntensity * distanceScale(for: event))
            } else if event.haptic == nil, event.category == .hazard {
                // "Path clear": a warning buzz still looping would say the opposite.
                await haptics.stop()
            }
            if profile.channels.contains(.speech), !(event.hapticOnly && buzzes) {
                await speech.speak(event.text, rate: profile.speechRate, interrupting: event.priority == .critical,
                                   volume: CallAnnouncementPolicy.volume(for: event, duringCall: isInCall,
                                                                       preferences: callSettings.preferences))
            }
            current = nil
            finished.send(FinishedAnnouncement(id: event.id, wasInterrupted: isCurrentInterrupted, isIdle: queue.isEmpty))
        }
        isDraining = false
    }

    /// Ramps obstacle haptics from 45% strength at 5 m to full strength at 0.5 m.
    /// If distance is unavailable, preserve the user's configured intensity.
    private func distanceScale(for event: AnnouncementEvent) -> Float {
        guard event.haptic == .obstacleNear || event.haptic == .obstacleNearer || event.haptic == .stop,
              let distance = event.distance, distance.isFinite else { return 1 }
        let clampedDistance = min(max(distance, 0.5), 5.0)
        let proximity = (5.0 - clampedDistance) / 4.5
        return Float(0.45 + proximity * 0.55)
    }
 
    private func nextFreshEvent() -> AnnouncementEvent? {
        while !queue.isEmpty {
            let event = queue.removeFirst()
            if !isStale(event), allowedNow(event) { return event }
        }
        return nil
    }
 
    private func isStale(_ event: AnnouncementEvent, now: Date = .now) -> Bool {
        if event.isExpired(at: now) { return true }
        return event.expiresAt == nil
            && event.priority <= .normal
            && now.timeIntervalSince(event.createdAt) > defaultStaleness
    }
 
    private func isDuplicate(_ event: AnnouncementEvent, now: Date = .now) -> Bool {
        // Asking the same thing twice ("where am I?") should get an answer both times
        if event.source == .userInteraction { return false }
        recentKeys = recentKeys.filter { now.timeIntervalSince($0.value) < dedupWindow }
        let key = event.dedupKey ?? event.text
        if recentKeys[key] != nil { return true }
        recentKeys[key] = now
        return false
    }
}
