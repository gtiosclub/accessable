import Foundation
import Observation

/// Owner: User Interaction (3.3). Opens one NFC scan window and says what each sticker names.
///
/// A window rather than a single read: one press, then as many plaques as the user taps before
/// the sheet closes. Walking a corridor should not cost a button press per door.
///
/// Everything the user hears from here goes through the announcement engine as
/// `.userInteraction`, so a scan is never filtered out by their verbosity or category settings:
/// they went and touched the thing, and an answer is the whole point.
@MainActor
@Observable
final class TagScanViewModel {
    /// What the last scan named, for anyone reading rather than listening. Speech is the real
    /// output; this is the low-vision half of the same answer.
    private(set) var lastReading: String?
    private(set) var isScanning = false

    /// Said when a tag read fine but wasn't one of ours — a transit card, a hotel key. The
    /// alternative is silence, which leaves a blind user unable to tell a foreign tag from a
    /// scan that never happened.
    static let foreignTag = "That isn't an AccessAble tag."
    /// Said when the read itself failed, in the app's own words. A system error's text is
    /// logged by the reader, never spoken.
    static let scanFailed = "The scan didn't finish."

    @ObservationIgnored private let services: AppServices?
    @ObservationIgnored private let announcer = TagAnnouncer()

    init(services: AppServices? = nil) {
        self.services = services
    }

    func scan() async {
        guard let services, !isScanning else { return }
        isScanning = true
        defer { isScanning = false }

        do {
            // One press, one window: the stream keeps yielding while the user taps their way
            // along a corridor, and finishes when they close the sheet. A clean finish is a
            // decision, not a failure, so it gets no announcement.
            for try await uri in services.tags.scans() {
                guard let payload = TagPayload.decode(uri) else {
                    lastReading = nil
                    // A foreign tag does not end the window — the next one may be ours.
                    await say(Self.foreignTag, category: .system)
                    continue
                }
                lastReading = payload.spokenName
                await services.announcements.submit(announcer.announcement(for: payload))
            }
        } catch let error as NFCTagReaderError {
            // Whatever was read before this stands, so the last one stays on screen.
            await say(error.errorDescription ?? Self.scanFailed, category: .system)
        } catch {
            await say(Self.scanFailed, category: .system)
        }
    }

    private func say(_ text: String, category: AnnouncementCategory) async {
        guard let services else { return }
        await services.announcements.submit(AnnouncementEvent(
            category: category,
            priority: .normal,
            text: text,
            source: .userInteraction
        ))
    }
}
