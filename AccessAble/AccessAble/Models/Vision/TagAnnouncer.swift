import Foundation

/// Says what a scanned NFC sticker names: "Room 342, Chemistry Lab."
/// Owner: Computer Vision (1.3). The tag counterpart to `SignAnnouncer`.
///
/// Where `SignAnnouncer` waits for two OCR reads to agree and then stays quiet about the same
/// plate for a while, this announces every scan. A tag read is something the user did on
/// purpose, with their hand on the object, and the answer is the whole point of having done it.
struct TagAnnouncer: Sendable {
    /// Longer than `SignAnnouncer`'s three seconds. A sign comes round again on the next frame,
    /// so a stale one is no loss; a scan happens once, and the user is waiting for it. This
    /// leaves room to queue behind a warning or two without being dropped as stale.
    var announcementLifetime: TimeInterval = 10

    init() {}

    func announcement(for payload: TagPayload, now: Date = .now) -> AnnouncementEvent {
        AnnouncementEvent(
            category: .landmark,
            priority: .normal,
            text: Self.sentence(for: payload),
            // A scan is a deliberate act, so `GuidanceProfile.allows` lets it through whatever
            // the user's verbosity and category settings say — the same treatment a spoken
            // command's reply gets.
            source: .userInteraction,
            createdAt: now,
            expiresAt: now.addingTimeInterval(announcementLifetime)
            // No dedupKey, deliberately. The engine drops events that repeat a key inside its
            // dedup window, and someone who taps a tag twice did it because they didn't catch
            // it the first time. A second tap must speak again.
        )
    }

    /// One short sentence, ending in a period, the way every other announcer phrases one.
    static func sentence(for payload: TagPayload) -> String {
        let name = payload.spokenName
        return name.hasSuffix(".") ? name : name + "."
    }
}
