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
    /// The current event was cut off by an obstacle warning and goes back in the queue.
    private var requeuesCurrent = false
    private var last: AnnouncementEvent?
    private var recentKeys: [String: Date] = [:]
 
    private let dedupWindow: TimeInterval = 4
    /// An ordinary event with no expiry of its own waits in the queue this long at most. Events
    /// whose timing matters ("Turn left now") carry their own `expiresAt`.
    private let defaultStaleness: TimeInterval = 30
 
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
        requeuesCurrent = false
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
 
    /// Everything is queued and said in turn, nothing dropped to make room. Only an obstacle or
    /// hazard warning cuts in on what is being said (see `interrupts`), and what it cut off is
    /// said again after it.
    private func enqueue(_ event: AnnouncementEvent) async {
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
 
        if let current, Self.interrupts(event, current) {
            isCurrentInterrupted = true
            // An ordinary announcement isn't lost to the warning; a warning that is superseded is.
            requeuesCurrent = current.category != .hazard
            await speech.stop() // drain() moves on to the warning right away
        }
        if !isDraining {
            isDraining = true
            Task { await drain() } // don't make the producer wait for speech to finish
        }
    }
 
    /// Whether `event` cuts off `current` rather than waiting for it: an obstacle or hazard
    /// warning that is spoken cuts in on anything that isn't one, and "Stop" on anything less
    /// urgent.
    static func interrupts(_ event: AnnouncementEvent, _ current: AnnouncementEvent) -> Bool {
        // A buzz or silent cue has nothing to say, so nothing to cut in for.
        guard !event.hapticOnly else { return false }
        if event.priority == .critical, current.priority < .critical { return true }
        let isWarning = event.category == .hazard && event.priority >= .high && !event.hapticOnly
        return isWarning && current.category != .hazard
    }

    private func drain() async {
        while let event = nextFreshEvent() {
            current = event
            isCurrentInterrupted = false
            requeuesCurrent = false
            last = event
            delivered.send(event)
            let buzzes = event.haptic != nil && profile.channels.contains(.haptics)
            if let haptic = event.haptic, buzzes {
                await haptics.play(haptic, intensity: profile.hapticIntensity * distanceScale(for: event))
            } else if event.haptic == nil, event.category == .hazard {
                // "Path clear": a warning buzz still looping would say the opposite.
                await haptics.stop()
            }
            // A haptic-only event with no haptic is a silent cue, e.g. a cleared path stopping a buzz.
            // Cut off (or paused) while its haptic played, before speech began: stopping speech
            // then did nothing, so it isn't started now; if it goes back in the queue, it is said then.
            if profile.channels.contains(.speech), !isCurrentInterrupted,
               !(event.hapticOnly && (buzzes || event.haptic == nil)) {
                let cutsIn = event.priority == .critical || (event.category == .hazard && event.priority >= .high)
                await speech.speak(event.text, rate: profile.speechRate, interrupting: cutsIn,
                                   volume: CallAnnouncementPolicy.volume(for: event, duringCall: isInCall,
                                                                       preferences: callSettings.preferences))
            }
            current = nil
            if requeuesCurrent, !isStale(event) {
                // Said again once the warning that cut it off has been said.
                let index = queue.firstIndex { $0.category != .hazard && $0.priority <= event.priority } ?? queue.endIndex
                queue.insert(event, at: index)
            }
            requeuesCurrent = false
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
