import Foundation
import Observation
import Synchronization
import Testing
@testable import AccessAble

@MainActor
private func waitForAnnouncements(
    on session: TripSessionViewModel,
    _ predicate: ([TripAnnouncement]) -> Bool
) async {
    while !predicate(session.announcements) {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let once = OnceResume(continuation)
            withObservationTracking {
                _ = session.announcements
            } onChange: {
                once.resume()
            }
            if predicate(session.announcements) { once.resume() }
        }
    }
}

@MainActor
struct OnboardingViewModelTests {
    @Test
    func walksThroughEveryStepInOrder() {
        let viewModel = OnboardingViewModel()
        #expect(viewModel.step == .accountRole)
        viewModel.chooseAccountRole(.volunteer)
        #expect(viewModel.step == .accountDetails)
        viewModel.displayName = "Alex"
        viewModel.finishAccountDetails()
        #expect(viewModel.step == .role)
        #expect(viewModel.accountRole == .volunteer)

        viewModel.chooseRole(.sighted)
        #expect(viewModel.step == .voiceOver)
        #expect(viewModel.profile == .sightedHelper)

        viewModel.answerVoiceOver(false)
        #expect(viewModel.step == .tutorial)
        #expect(viewModel.usesVoiceOver == false)

        viewModel.finishTutorial()
        #expect(viewModel.step == .complete)

        viewModel.repeatTutorial()
        #expect(viewModel.step == .tutorial)
    }

    @Test
    func blindUsersGetTheBlindPreset() {
        let viewModel = OnboardingViewModel()
        viewModel.chooseRole(.blind)
        #expect(viewModel.profile == .blind)
    }
}

@MainActor
@Suite(.timeLimit(.minutes(1)))
struct TripSessionViewModelTests {
    private let plan = TripPlan(place: SampleContent.places[0], route: nil, isRecording: false)

    @Test
    func keepsOnlyTheMostRecentAnnouncements() {
        let session = TripSessionViewModel(plan: plan)
        for index in 0..<5 {
            session.add(TripAnnouncement(text: "Note \(index)", kind: .info))
        }
        #expect(session.announcements.count == TripSessionViewModel.visibleAnnouncementLimit)
        #expect(session.latestAnnouncement?.text == "Note 4")
        #expect(session.announcements.first?.text == "Note 2")
    }

    // a timer that never fires fails the test instead of hanging the run
    @Test(.timeLimit(.minutes(1)))
    func barsFadeAwayAfterTheirLifetime() async throws {
        let clock = ManualClock()
        let session = TripSessionViewModel(
            plan: plan, warningLifetime: .seconds(8), infoLifetime: .seconds(12), clock: clock
        )
        session.add(TripAnnouncement(text: "Pillar ahead", kind: .warning))
        session.add(TripAnnouncement(text: "Turn left", kind: .info))
        try await clock.waitForSleepers(2)

        // The warning has gone; the direction lasts longer.
        clock.advance(by: .seconds(8) + .milliseconds(1))
        await waitForAnnouncements(on: session) { $0.count <= 1 }
        #expect(session.announcements.map(\.text) == ["Turn left"])

        clock.advance(by: .seconds(4))
        await waitForAnnouncements(on: session) { $0.isEmpty }
        #expect(session.announcements.isEmpty)
    }

    @Test
    func helpPhrasesOpenCallHelp() {
        #expect(TripSessionViewModel.asksForHelp("Call help"))
        #expect(TripSessionViewModel.asksForHelp("please call for help now"))
        #expect(TripSessionViewModel.asksForHelp("Call a volunteer"))
        #expect(!TripSessionViewModel.asksForHelp("Is the door on my left?"))
    }

    @Test
    func repeatAsksForTheWarningOrTheLastThingSaid() {
        #expect(TripSessionViewModel.asksToRepeat("Repeat warning") == true)
        #expect(TripSessionViewModel.asksToRepeat("can you repeat the obstacle") == true)
        #expect(TripSessionViewModel.asksToRepeat("Repeat") == false)
        #expect(TripSessionViewModel.asksToRepeat("say that again") == false)
        #expect(TripSessionViewModel.asksToRepeat("Is there a warning sign?") == nil)
    }

    @Test(arguments: [
        ("Report construction.", ReportKind.construction),
        ("report a work zone", .construction),
        ("Report road work", .construction),
        ("report roadwork, please", .construction),
        ("Report blocked path", .blockedPath),
        ("report something blocking the sidewalk", .blockedPath),
        ("Report an obstruction", .blockedPath),
        ("report obstacle", .blockedPath),
        ("Report closed entrance", .closedEntrance),
        ("report the door is locked", .closedEntrance),
        ("Report doorway closed", .closedEntrance),
        ("Report elevator", .elevatorOut),
        ("report the lift is out", .elevatorOut),
        ("Report other.", .other),
        ("report other problem", .other),
        ("Report something else", .other),
        ("I want to report construction", .construction),
        ("Please report blocked path", .blockedPath),
        ("I\u{2019}d like to report a closed entrance.", .closedEntrance),
        ("i need to report the elevator", .elevatorOut),
        ("Can I report something else?", .other),
        ("REPORT   construction", .construction),
        ("Okay, report construction", .construction),
        ("I would like to report a blocked path", .blockedPath),
        ("Report the elevator door is closed", .elevatorOut),
    ])
    func reportCommandsNameTheirKind(_ text: String, kind: ReportKind) {
        #expect(TripSessionViewModel.reportCommand(for: text) == .kind(kind))
    }

    /// A closed entrance is often blocked too; it is reported as the closed entrance.
    @Test
    func aClosedEntranceIsNotABlockedPath() {
        #expect(TripSessionViewModel.reportCommand(for: "Report blocked entrance, it's closed") == .kind(.closedEntrance))
        #expect(TripSessionViewModel.reportCommand(for: "Report blocked entrance") == .kind(.blockedPath))
    }

    @Test(arguments: ["Report a problem", "Report.", "report", "I want to report"])
    func aReportWithoutAKindIsUnknown(_ text: String) {
        #expect(TripSessionViewModel.reportCommand(for: text) == .unknown)
    }

    @Test(arguments: [
        "What does this report say?",
        "Is there a construction sign?",
        "reporter on the corner",
        "Describe surroundings",
        "",
    ])
    func otherWordsAreNotAReport(_ text: String) {
        #expect(TripSessionViewModel.reportCommand(for: text) == nil)
    }

    @Test
    func frontEndMicOnlyFlipsTheButton() async {
        let session = TripSessionViewModel(plan: plan)
        #expect(session.isMicOff)
        await session.toggleMicrophone()
        #expect(!session.isMicOff)
        #expect(!session.isListening)
    }

    @Test
    func frontEndOnlyIsNotSpokenByTheEngine() {
        #expect(!TripSessionViewModel(plan: plan).isSpokenByEngine)
        #expect(TripSessionViewModel(plan: plan).directionsStatus == nil)
    }

    @Test
    func describeCommandsAddTheirSampleResponse() {
        let session = TripSessionViewModel(plan: plan, announcements: [])
        #expect(session.run(.describeLocation))
        #expect(session.latestAnnouncement?.text == VoiceCommandHint.describeLocation.sampleResponse?.text)
        #expect(session.latestAnnouncement?.kind == .info)

        #expect(session.run(.repeatWarning))
        #expect(session.latestAnnouncement?.text == SampleContent.pillarWarning)
        #expect(session.latestAnnouncement?.kind == .warning)
    }

    @Test
    func callHelpIsLeftToTheScreen() {
        let session = TripSessionViewModel(plan: plan, announcements: [])
        #expect(!session.run(.callHelp))
        #expect(session.announcements.isEmpty)
    }

    @Test
    func pauseAndBlockedRouteAreExclusive() {
        let session = TripSessionViewModel(plan: plan)
        session.simulateBlockedRoute()
        #expect(session.isRouteBlocked)

        session.pause()
        #expect(session.isPaused)
        #expect(!session.isRouteBlocked)

        session.resume()
        #expect(!session.isPaused)
    }

    // Said aloud, not only shown: what happened and what to do next.
    @Test(.timeLimit(.minutes(1)))
    func aBlockedRouteIsSpokenWithWhatToDo() async {
        let engine = SpokenBlockedRoute()
        var services = AppServices.preview
        services.announcements = engine
        let session = TripSessionViewModel(plan: plan, services: services)
        session.simulateBlockedRoute()

        var said = engine.events.makeAsyncIterator()
        let event = await said.next()
        #expect(event?.text == "Route blocked. There's no way around it, so you'll need a new route. Tap Re-Route.")
        #expect(event?.category == .hazard)
        #expect(event?.haptic == .routeBlocked)
    }

    @Test
    func rerouteClearsTheBlockWithoutScriptedDirections() {
        let session = TripSessionViewModel(plan: plan, announcements: [])
        session.simulateBlockedRoute()
        session.reroute()
        #expect(!session.isRouteBlocked)
        // directions come only from TripManager; front end only has none
        #expect(session.announcements.isEmpty)
    }
}

@MainActor
struct AppRouterTests {
    @Test
    func pushPopAndReturnToLanding() {
        let router = AppRouter()
        router.push(.search)
        router.push(.callHelp)
        #expect(router.path == [.search, .callHelp])

        router.pop()
        #expect(router.path == [.search])

        router.push(.settings)
        router.popToRoot()
        #expect(router.path.isEmpty)
    }

    @Test
    func popOnEmptyPathDoesNothing() {
        let router = AppRouter()
        router.pop()
        #expect(router.path.isEmpty)
    }
}

@MainActor
@Suite(.timeLimit(.minutes(1)))
struct PlaceSearchViewModelTests {
    private func names(_ name: String, _ query: String) -> [String] {
        PlaceSearchViewModel.matchedRanges(in: name, for: query).map { String(name[$0]) }
    }

    @Test
    func highlightsTheMatchedText() {
        #expect(names("CULC Room 152", "room") == ["Room"])
        #expect(names("Clough Undergraduate Learning Commons", "culc") == ["C", "U", "L", "C"])
        #expect(names("Clough Undergraduate Learning Commons", "xyz").isEmpty)
        #expect(names("Anything", "  ").isEmpty)
    }

    private func waitUntil(_ condition: () -> Bool) async {
        while !condition() {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                let once = OnceResume(continuation)
                withObservationTracking {
                    _ = condition()
                } onChange: {
                    once.resume()
                }
                if condition() { once.resume() }
            }
        }
    }

    @Test
    func resultsSettleAfterAPauseInTyping() async throws {
        let clock = ManualClock()
        let search = PlaceSearchViewModel(clock: clock)
        let listening = Task { await search.start() }
        defer { listening.cancel() }

        search.query = "library"
        #expect(search.isSearching)
        #expect(search.suggestions.isEmpty)
        try await clock.waitForSleepers(1)
        clock.advance(by: PlaceSearchViewModel.debounce)
        await waitUntil { !search.isSearching }
        #expect(search.suggestions.map(\.title) == ["Georgia Tech Library"])
        #expect(search.destinationSearch.resultsAnnouncement == "1 result for library")
        #expect(search.resultsSummary == "1 result for library")
    }

    @Test
    func saysWhenNothingMatches() async throws {
        let clock = ManualClock()
        let search = PlaceSearchViewModel(clock: clock)
        let listening = Task { await search.start() }
        defer { listening.cancel() }

        search.query = "zzzz"
        try await clock.waitForSleepers(1)
        clock.advance(by: PlaceSearchViewModel.debounce)
        await waitUntil { !search.isSearching }
        #expect(search.showsNoResults)
        #expect(search.destinationSearch.resultsAnnouncement == "No results for zzzz")
    }

    @Test
    func saysWhenSuggestionsCantLoad() async throws {
        let clock = ManualClock()
        let search = PlaceSearchViewModel(search: FailingDestinationSearch(), clock: clock)
        let listening = Task { await search.start() }
        defer { listening.cancel() }

        search.query = "Clough"
        try await clock.waitForSleepers(1)
        clock.advance(by: PlaceSearchViewModel.debounce)
        await waitUntil { !search.isSearching }
        #expect(search.problem == .suggestionsUnavailable)
        #expect(!search.showsNoResults)
        #expect(search.destinationSearch.resultsAnnouncement == nil)
        #expect(search.resultsSummary == "No results")
    }

    @Test
    func failedLookupSaysWhatToTry() {
        let problem = SearchProblem.lookupFailed(SearchSuggestion(title: "Clough", subtitle: "Atlanta, GA"))

        #expect(problem.message == "Couldn't get details for Clough. Check your connection and try again.")
    }

    @Test
    func pickingAResultResolvesARealDestination() async throws {
        let clock = ManualClock()
        let search = PlaceSearchViewModel(clock: clock)
        let listening = Task { await search.start() }
        defer { listening.cancel() }

        search.query = "student"
        try await clock.waitForSleepers(1)
        clock.advance(by: PlaceSearchViewModel.debounce)
        await waitUntil { !search.suggestions.isEmpty }
        let suggestion = try #require(search.suggestions.first)
        search.select(suggestion)
        await waitUntil { search.selectedDestination != nil }
        #expect(search.selectedDestination?.name == "John Lewis Student Center")
        #expect(search.selectedDestination?.address == "351 Ferst Dr NW, Atlanta, GA")
    }

    @Test
    func categoriesSearchForThatKindOfPlace() {
        let search = PlaceSearchViewModel()
        search.category = .parks
        #expect(search.isFiltering)
        #expect(search.searchText == "parks")
        #expect(search.destinationSearch.query == "parks")
        search.query = "Clough"
        search.search()
        #expect(search.searchText == "Clough parks")
        search.clearFilters()
        #expect(!search.isFiltering)
        #expect(search.destinationSearch.query.isEmpty)
    }

    @Test
    func resultsThatArriveWhileTheScreenIsHiddenShowOnReturn() async throws {
        let search = PlaceSearchViewModel()
        search.query = "library"
        search.search()
        #expect(search.isSearching)

        let listening = Task { await search.start() }
        defer { listening.cancel() }
        await waitUntil { !search.isSearching }
        #expect(search.suggestions.map(\.title) == ["Georgia Tech Library"])
    }

    @Test
    func aNewSearchScreenDoesntShowAnEarlierScreensResults() async throws {
        let search = PlaceSearchViewModel(search: EarlierScreensSearch())
        // returns once the replayed results have been taken in
        await search.start()
        #expect(search.suggestions.isEmpty)
        #expect(!search.showsNoResults)
    }

    @Test
    func typingAStartingPointDoesntMarkTheResultsAsSearching() {
        let search = PlaceSearchViewModel()
        search.originQuery = "CULC"
        #expect(!search.isSearching)
    }

    @Test
    func leavingMidTypingDoesntLeaveTheResultsSearching() {
        let search = PlaceSearchViewModel()
        search.query = "Clough"
        #expect(search.isSearching)
        search.stop()
        #expect(!search.isSearching)
    }

    @Test
    func leavingDropsALookupStillInFlight() async throws {
        let lookup = SlowLookupSearch()
        let search = PlaceSearchViewModel(search: lookup)
        let suggestion = SearchSuggestion(title: "Clough", subtitle: "")
        search.select(suggestion)
        #expect(search.isResolving(suggestion))
        search.stop()
        #expect(!search.isResolving(suggestion))
        await lookup.finish()
        #expect(search.selectedDestination == nil)
    }

    @Test
    func searchedPlacesCarryTheirDestinationToTheTrip() {
        let destination = Destination(
            name: "Clough Undergraduate Learning Commons",
            coordinate: GeoCoordinate(latitude: 33.7746, longitude: -84.3964)
        )
        let place = SamplePlace(destination: destination)
        #expect(place.name == destination.name)
        #expect(place.latitude == 33.7746)
        #expect(place.longitude == -84.3964)
        #expect(place.address.isEmpty)
        #expect(place.recordedRouteCount == 0)
    }

    @Test
    func fromIsMyLocationUntilAPlaceIsPicked() {
        let search = PlaceSearchViewModel()
        #expect(search.origin == .myLocation)
        #expect(!search.canSwap)
        #expect(search.originResults.allSatisfy { $0.isSaved })

        let library = SampleContent.places[0]
        search.chooseOrigin(.place(library))
        #expect(search.origin.place == library)
        #expect(search.canSwap)

        search.swap()
        #expect(search.origin == .myLocation)
        #expect(search.query == library.name)
        #expect(search.settledQuery == library.name)
    }

    @Test
    func distancesReadAsAWalk() {
        #expect(PlaceSearchViewModel.distanceText(metres: 352, distances: .metric) == "350 m · about 5 min walk")
        #expect(PlaceSearchViewModel.distanceText(metres: 3, distances: .metric) == "10 m · about 1 min walk")
        #expect(PlaceSearchViewModel.distanceText(metres: 1840, distances: .metric) == "1.8 km · about 26 min walk")
        #expect(PlaceSearchViewModel.distanceText(metres: 3, distances: .imperial) == "25 ft · about 1 min walk")
        #expect(PlaceSearchViewModel.distanceText(metres: 1840, distances: .imperial) == "1.1 mi · about 26 min walk")
    }
}

/// Suggestions that never load, as when the phone is offline. Replays the failure, so a
/// listener that subscribes after the query still gets it.
@MainActor
private struct FailingDestinationSearch: DestinationSearching {
    private let results = Broadcaster<Result<[SearchSuggestion], DestinationSearchError>>(replaysLatest: true)

    func suggestions() -> AsyncStream<Result<[SearchSuggestion], DestinationSearchError>> {
        results.stream()
    }

    func update(query: String) {
        results.send(.failure(.suggestionsUnavailable))
    }

    func resolve(_ suggestion: SearchSuggestion) async throws -> Destination {
        throw DestinationSearchError.noMatch
    }
}

/// Replays an earlier screen's results to a new listener, as the real service does, then ends.
@MainActor
private struct EarlierScreensSearch: DestinationSearching {
    func suggestions() -> AsyncStream<Result<[SearchSuggestion], DestinationSearchError>> {
        AsyncStream { continuation in
            continuation.yield(.success([SearchSuggestion(title: "Georgia Tech Library", subtitle: "")]))
            continuation.finish()
        }
    }

    func update(query: String) {}

    func resolve(_ suggestion: SearchSuggestion) async throws -> Destination {
        throw DestinationSearchError.noMatch
    }
}

/// Finds every place only after `finish()`, even when the lookup is cancelled.
@MainActor
private final class SlowLookupSearch: DestinationSearching {
    private let results = Broadcaster<Result<[SearchSuggestion], DestinationSearchError>>()
    private var gate: CheckedContinuation<Void, Never>?
    private var finished = false
    private var handled: CheckedContinuation<Void, Never>?
    private var isHandled = false

    func suggestions() -> AsyncStream<Result<[SearchSuggestion], DestinationSearchError>> {
        results.stream()
    }

    func update(query: String) {}

    func resolve(_ suggestion: SearchSuggestion) async throws -> Destination {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            if finished {
                continuation.resume()
            } else {
                gate = continuation
            }
        }
        // after the caller has dealt with the place, which it does on the main actor without waiting again
        Task {
            isHandled = true
            handled?.resume()
            handled = nil
        }
        return Destination(name: suggestion.title, coordinate: GeoCoordinate(latitude: 33.7746, longitude: -84.3964))
    }

    /// Lets the lookup find its place, returning once the caller has dealt with it.
    func finish() async {
        finished = true
        gate?.resume()
        gate = nil
        if !isHandled { await withCheckedContinuation { handled = $0 } }
    }
}

/// Hands each submitted event to the test.
private actor SpokenBlockedRoute: AnnouncementEngineProtocol {
    nonisolated let events: AsyncStream<AnnouncementEvent>
    private nonisolated let continuation: AsyncStream<AnnouncementEvent>.Continuation

    init() { (events, continuation) = AsyncStream.makeStream() }

    func submit(_ event: AnnouncementEvent) async { continuation.yield(event) }
    nonisolated func deliveredEvents() -> AsyncStream<AnnouncementEvent> { AsyncStream { $0.finish() } }
    func repeatLast() async {}
    func pause() async {}
    func resume() async {}
    func updateProfile(_ profile: GuidanceProfile) async {}
    func setInCall(_ inCall: Bool) async {}
}
