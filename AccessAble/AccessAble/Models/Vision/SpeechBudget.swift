import Foundation

/// The one limit on how much the camera says, across every announcer. Owner: Computer Vision (1.1).
///
/// Each announcer (path, approach, crowd, camera hints, street signs, "take me to…") keeps
/// itself quiet, but none of them knows what the others just said, so together they could
/// talk without a break. This sits after all of them:
/// - At most one event per frame gets through: the most urgent, a hazard winning a tie.
/// - A spoken event within `minimumGap` of the last one is dropped unless it is more urgent
///   than that one was, or is a hazard following something that wasn't. "Stop" always gets
///   through.
/// - Haptic-only events never use up the gap, since they say nothing, and a silent cue (no
///   buzz either) always gets through.
/// - "Straight ahead now" is the answer to the instruction just given, so the gap since that
///   instruction doesn't hold it back.
struct SpeechBudget: Sendable {
    var minimumGap: TimeInterval = 3

    private var lastSpoken: TimeInterval = -.infinity
    private var lastPriority: AnnouncementPriority?
    private var lastWasHazard = false

    init() {}

    /// What to deliver from one frame's events, at the frame's capture time.
    mutating func admit(_ events: [AnnouncementEvent], at time: TimeInterval) -> [AnnouncementEvent] {
        // max(by:) keeps the first of equals, so ties go to the order the announcers ran in,
        // except that a hazard beats anything else as urgent.
        // A silent cue (a cleared path stopping its warning's buzz) says nothing and always goes:
        // held back, the buzz would carry on over a clear path.
        let silent = events.filter { $0.hapticOnly && $0.haptic == nil }
        let spoken = events.filter { !$0.hapticOnly }.max { rank($0) < rank($1) }
        if let spoken, isAllowed(spoken, at: time) {
            lastSpoken = time
            lastPriority = spoken.priority
            lastWasHazard = spoken.category == .hazard
            return silent + [spoken]
        }
        let buzz = events.filter { $0.hapticOnly && $0.haptic != nil }.max { $0.priority < $1.priority }
        return silent + (buzz.map { [$0] } ?? [])
    }

    private func rank(_ event: AnnouncementEvent) -> Int {
        event.priority.rawValue * 2 + (event.category == .hazard ? 1 : 0)
    }

    /// A hazard is announced once per band, so dropping one here means it is never heard:
    /// within the gap it still gets through when what was last said wasn't a hazard (a sign,
    /// the sidewalk, a crossing). Between hazards the gap holds; each announcer already
    /// paces itself.
    private func isAllowed(_ event: AnnouncementEvent, at time: TimeInterval) -> Bool {
        if event.dedupKey == ObstacleAnnouncer.straightAheadKey { return true }
        let priority = event.priority
        if priority == .critical || time - lastSpoken >= minimumGap { return true }
        if event.category == .hazard, !lastWasHazard { return true }
        return lastPriority.map { priority > $0 } ?? true
    }
}
