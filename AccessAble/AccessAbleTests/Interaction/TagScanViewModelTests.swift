import Foundation
import Testing
@testable import AccessAble

/// Plays back a scripted window, so the view model can be driven without CoreNFC — which does
/// not exist in the Simulator at all.
private struct ScriptedTagScanner: TagScanning {
    var uris: [String] = []
    /// How the window ended. nil is a clean close, the way dismissing the sheet reads.
    var endsWith: (any Error)?

    func scans() -> AsyncThrowingStream<String, any Error> {
        AsyncThrowingStream { continuation in
            for uri in uris { continuation.yield(uri) }
            continuation.finish(throwing: endsWith)
        }
    }
}

private actor RecordingAnnouncements: AnnouncementEngineProtocol {
    private(set) var submitted: [AnnouncementEvent] = []

    func submit(_ event: AnnouncementEvent) async { submitted.append(event) }

    nonisolated func deliveredEvents() -> AsyncStream<AnnouncementEvent> { AsyncStream { $0.finish() } }
    func repeatLast() async {}
    func pause() async {}
    func resume() async {}
    func updateProfile(_ profile: GuidanceProfile) async {}
    func setInCall(_ inCall: Bool) async {}
}

@MainActor
struct TagScanViewModelTests {
    private func viewModel(
        _ scanner: ScriptedTagScanner, announcements: RecordingAnnouncements
    ) -> TagScanViewModel {
        var services = AppServices.preview
        services.tags = scanner
        services.announcements = announcements
        return TagScanViewModel(services: services)
    }

    private static let room = "accessable://place?name=RM.%20342%20Chemistry%20Lab&kind=room"
    private static let elevator = "accessable://place?name=ELEVATOR"

    @Test
    func aScanSaysWhatTheStickerNames() async {
        let announcements = RecordingAnnouncements()
        let viewModel = viewModel(ScriptedTagScanner(uris: [Self.room]), announcements: announcements)

        await viewModel.scan()

        let events = await announcements.submitted
        #expect(events.count == 1)
        #expect(events.first?.text == "Room 342, Chemistry Lab.")
        #expect(events.first?.category == .landmark)
        // Never filtered by the user's verbosity or category settings: they asked for this.
        #expect(events.first?.source == .userInteraction)
        #expect(viewModel.lastReading == "Room 342, Chemistry Lab")
        #expect(!viewModel.isScanning)
    }

    @Test
    func onePressReadsSeveralTagsInARow() async {
        // The point of the window: walking a corridor must not cost a press per door.
        let announcements = RecordingAnnouncements()
        let viewModel = viewModel(
            ScriptedTagScanner(uris: [Self.room, Self.elevator]), announcements: announcements
        )

        await viewModel.scan()

        let events = await announcements.submitted
        #expect(events.map(\.text) == ["Room 342, Chemistry Lab.", "Elevator."])
        #expect(viewModel.lastReading == "Elevator")
    }

    @Test
    func tappingTheSameTagTwiceSaysItTwice() async {
        // Someone who taps again did it because they did not catch it the first time. The
        // engine drops a repeated dedupKey, so a scan must not carry one.
        let announcements = RecordingAnnouncements()
        let viewModel = viewModel(
            ScriptedTagScanner(uris: [Self.room, Self.room]), announcements: announcements
        )

        await viewModel.scan()

        let events = await announcements.submitted
        #expect(events.count == 2)
        #expect(events.allSatisfy { $0.dedupKey == nil })
    }

    @Test
    func aSecondWindowSaysItAgainToo() async {
        let announcements = RecordingAnnouncements()
        let viewModel = viewModel(ScriptedTagScanner(uris: [Self.room]), announcements: announcements)

        await viewModel.scan()
        await viewModel.scan()

        #expect(await announcements.submitted.count == 2)
    }

    @Test
    func aForeignTagSaysSoRatherThanGoingSilent() async {
        // A transit card or a hotel key reads fine and means nothing to us. Silence would
        // leave a blind user unable to tell that from a scan that never happened.
        let announcements = RecordingAnnouncements()
        let viewModel = viewModel(
            ScriptedTagScanner(uris: ["https://example.com/not-ours"]), announcements: announcements
        )

        await viewModel.scan()

        let events = await announcements.submitted
        #expect(events.count == 1)
        #expect(events.first?.text == TagScanViewModel.foreignTag)
        #expect(events.first?.category == .system)
        #expect(events.first?.source == .userInteraction)
        #expect(viewModel.lastReading == nil)
    }

    @Test
    func aForeignTagDoesNotCloseTheWindow() async {
        let announcements = RecordingAnnouncements()
        let viewModel = viewModel(
            ScriptedTagScanner(uris: ["https://example.com/not-ours", Self.room]),
            announcements: announcements
        )

        await viewModel.scan()

        let events = await announcements.submitted
        #expect(events.map(\.text) == [TagScanViewModel.foreignTag, "Room 342, Chemistry Lab."])
        #expect(viewModel.lastReading == "Room 342, Chemistry Lab")
    }

    @Test
    func closingTheSheetSaysNothing() async {
        // Dismissing is a decision, not a failure.
        let announcements = RecordingAnnouncements()
        let viewModel = viewModel(ScriptedTagScanner(), announcements: announcements)

        await viewModel.scan()

        #expect(await announcements.submitted.isEmpty)
        #expect(viewModel.lastReading == nil)
    }

    @Test
    func aTimedOutWindowSaysSo() async {
        // The sheet closing is invisible to a blind user, and further taps would do nothing.
        let announcements = RecordingAnnouncements()
        let viewModel = viewModel(
            ScriptedTagScanner(uris: [Self.room], endsWith: NFCTagReaderError.timedOut),
            announcements: announcements
        )

        await viewModel.scan()

        let events = await announcements.submitted
        #expect(events.map(\.text) == ["Room 342, Chemistry Lab.", "Tag scanning stopped."])
        // What was read before the timeout still stands.
        #expect(viewModel.lastReading == "Room 342, Chemistry Lab")
    }

    @Test
    func aReaderThatCannotScanSaysSoInTheAppsOwnWords() async {
        let announcements = RecordingAnnouncements()
        let viewModel = viewModel(
            ScriptedTagScanner(endsWith: NFCTagReaderError.unsupported), announcements: announcements
        )

        await viewModel.scan()

        let events = await announcements.submitted
        #expect(events.count == 1)
        #expect(events.first?.text == NFCTagReaderError.unsupported.errorDescription)
        #expect(events.first?.category == .system)
    }

    @Test
    func anUnknownFailureFallsBackToTheAppsOwnWording() async {
        struct Surprise: Error {}
        let announcements = RecordingAnnouncements()
        let viewModel = viewModel(ScriptedTagScanner(endsWith: Surprise()), announcements: announcements)

        await viewModel.scan()

        // A system error's text is logged by the reader, never spoken.
        #expect(await announcements.submitted.first?.text == TagScanViewModel.scanFailed)
    }

    @Test
    func withoutServicesAScanDoesNothing() async {
        let viewModel = TagScanViewModel()
        await viewModel.scan()
        #expect(viewModel.lastReading == nil)
        #expect(!viewModel.isScanning)
    }
}
