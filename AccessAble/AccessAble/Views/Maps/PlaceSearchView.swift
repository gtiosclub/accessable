import SwiftUI

/// Owner: Maps (2.x). "Search Destination": From and To fields (From is the current location
/// unless another place is picked), category chips, live results with the matched letters
/// lit and distances from the user, then saved and recent places.
/// Searches `SampleContent` until the destination search service is wired in.
struct PlaceSearchView: View {
    @Environment(AppRouter.self) private var router
    @State private var search: PlaceSearchViewModel
    @State private var showsAllSaved = false
    @State private var showsAllRecents = false
    @FocusState private var focusedField: PlaceSearchViewModel.Field?

    private static let collapsedCount = 2

    init(services: AppServices? = nil) {
        _search = State(initialValue: PlaceSearchViewModel(services: services))
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                VStack(alignment: .leading, spacing: 16) {
                    ScreenHeader(title: "Search Destination") { router.pop() }
                    fieldRow(.origin)
                    fieldRow(.destination)
                    searchProgress
                }

                if focusedField == .origin {
                    originChoices
                } else {
                    categoryChips
                    if search.isFiltering {
                        resultsList
                    }
                    placeSection(
                        "Saved Locations",
                        places: SampleContent.savedPlaces,
                        isExpanded: $showsAllSaved,
                        moreLabel: "More saved locations"
                    )
                    placeSection(
                        "Recents",
                        places: SampleContent.recentPlaces,
                        isExpanded: $showsAllRecents,
                        moreLabel: "More recent locations"
                    )
                }
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 32)
            .animation(.easeOut(duration: 0.2), value: search.results)
            .animation(.easeOut(duration: 0.2), value: focusedField)
        }
        .scrollDismissesKeyboard(.interactively)
        .background(Color.black.ignoresSafeArea())
        .toolbar(.hidden, for: .navigationBar)
        .accessibilityAction(.escape) { router.pop() }
        // Choosing a category; follows the Haptics setting.
        .onChange(of: search.category) { Haptics.play(.selection) }
        .task { await search.start() }
        .onDisappear { search.stop() }
        .onChange(of: search.settledQuery) {
            guard search.isFiltering else { return }
            AccessibilityNotification.Announcement(search.resultsSummary).post()
        }
    }

    // MARK: - From / To

    /// "From:" / "To:" and an outlined capsule field with a dictation button.
    private func fieldRow(_ field: PlaceSearchViewModel.Field) -> some View {
        let isOrigin = field == .origin
        let text = isOrigin ? $search.originQuery : $search.query
        let isListening = search.dictatingField == field
        return HStack(spacing: 10) {
            Text(isOrigin ? "From:" : "To:")
                .font(.title3.weight(.semibold))
                .foregroundStyle(Theme.lightGrey)
                .accessibilityHidden(true)
            HStack(spacing: 8) {
                TextField(
                    isOrigin ? "From" : "To",
                    text: text,
                    prompt: Text(prompt(for: field)).foregroundStyle(promptColor(for: field))
                )
                .font(.title2)
                .foregroundStyle(Theme.textOffWhite)
                .focused($focusedField, equals: field)
                .submitLabel(isOrigin ? .next : .search)
                .onSubmit {
                    search.search()
                    if isOrigin { focusedField = .destination }
                }
                .accessibilityLabel(isOrigin ? "From" : "To")
                .accessibilityValue(isOrigin && search.originQuery.isEmpty ? originName : text.wrappedValue)
                .agentTextField(
                    isOrigin ? "From" : "To",
                    // Focusing the field shows its matches, as when typing by hand.
                    text: Binding(get: { text.wrappedValue }, set: {
                        text.wrappedValue = $0
                        focusedField = field
                    }),
                    hint: isOrigin
                        ? "starting point; empty means My Location, \(search.locationDetail)"
                        : "destination search; matching places are listed as buttons",
                    onSubmit: {
                        search.search()
                        if isOrigin { focusedField = .destination }
                    }
                )

                if !text.wrappedValue.isEmpty {
                    Button {
                        text.wrappedValue = ""
                        search.search()
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.title3)
                            .foregroundStyle(Theme.lightGrey)
                            .frame(minWidth: 32, minHeight: AccessibilityMetrics.minimumTapTarget)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(isOrigin ? "Clear starting point" : "Clear search")
                    .agentButton(isOrigin ? "Clear starting point" : "Clear search") {
                        text.wrappedValue = ""
                        search.search()
                    }
                }
                Button {
                    Task { await search.toggleDictation(into: field) }
                } label: {
                    Image(systemName: isListening ? "waveform" : "microphone")
                        .font(.title2.bold())
                        .foregroundStyle(isListening ? Theme.red : Theme.textOffWhite)
                        .symbolEffect(.variableColor.iterative, isActive: isListening)
                        .frame(minWidth: 32, minHeight: AccessibilityMetrics.minimumTapTarget)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(isListening ? "Stop dictating" : "Dictate \(isOrigin ? "starting point" : "destination")")
            }
            .padding(.leading, 16)
            .padding(.trailing, 12)
            .frame(minHeight: 52)
            .overlay(Capsule().strokeBorder(Theme.fieldBorder, lineWidth: 1))
            .contentShape(Capsule())
            .onTapGesture { focusedField = field }
        }
    }

    /// "Current Location" (or the picked starting point) and "Search" while empty.
    private func prompt(for field: PlaceSearchViewModel.Field) -> String {
        switch field {
        case .destination: "Search"
        case .origin:
            focusedField == .origin ? "Choose a starting point" : (search.origin.place?.name ?? "Current Location")
        }
    }

    /// A picked starting point reads as filled in; the placeholders are grey.
    private func promptColor(for field: PlaceSearchViewModel.Field) -> Color {
        field == .origin && focusedField != .origin && search.origin.place != nil
            ? Theme.textOffWhite
            : Theme.lightGrey
    }

    private var originName: String {
        search.origin.place?.name ?? "My Location, \(search.locationDetail)"
    }

    /// A thin bar while typing settles, so it is clear the results are about to update.
    private var searchProgress: some View {
        ProgressView()
            .progressViewStyle(.linear)
            .tint(Theme.cyan)
            .opacity(search.isSearching ? 1 : 0)
            .frame(height: 2)
            .padding(.top, -12)
            .accessibilityHidden(true)
    }

    // MARK: - Choosing From

    private var originChoices: some View {
        VStack(alignment: .leading, spacing: 14) {
            Button {
                Haptics.play(.selection)
                search.chooseOrigin(.myLocation)
                focusedField = .destination
            } label: {
                HStack(spacing: 16) {
                    Image(systemName: "location.fill")
                        .font(.title2)
                        .foregroundStyle(.black)
                        .frame(width: 56, height: 56)
                        .background(Theme.cyan, in: Circle())
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Your location").font(.title3)
                        Text(search.locationDetail).font(.subheadline).foregroundStyle(.white.opacity(0.75))
                    }
                    Spacer(minLength: 0)
                    if search.origin == .myLocation {
                        Image(systemName: "checkmark").foregroundStyle(Theme.cyan)
                    }
                }
                .foregroundStyle(.white)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Your location, \(search.locationDetail)")
            .accessibilityAddTraits(search.origin == .myLocation ? [.isButton, .isSelected] : .isButton)
            .agentButton("Your location", hint: "start from where you are", isSelected: search.origin == .myLocation) {
                search.chooseOrigin(.myLocation)
                focusedField = .destination
            }

            sectionTitle(search.originQuery.isEmpty ? "Saved places" : "Matches")
            ForEach(search.originResults) { place in
                PlaceRow(
                    place: place,
                    highlight: search.settledOriginQuery,
                    distance: search.distanceText(to: place),
                    hint: "Plans from here. A live trip still starts where you are."
                ) {
                    Haptics.play(.selection)
                    search.chooseOrigin(.place(place))
                    focusedField = .destination
                }
            }
            if search.originResults.isEmpty {
                Text("No places match.").foregroundStyle(.white)
            }
            Text("Walking directions start where you are. Another starting point is for looking at the route.")
                .font(.footnote)
                .foregroundStyle(.white.opacity(0.7))
        }
    }

    // MARK: - Filtering

    /// Figma "Category": cyan capsules; the chosen one turns black with a cyan outline.
    private var categoryChips: some View {
        FlowLayout(spacing: 16) {
            ForEach(PlaceCategory.allCases, id: \.self) { chip($0) }
        }
    }

    private func chip(_ item: PlaceCategory) -> some View {
        let isSelected = search.category == item
        let count = search.count(of: item)
        return Button {
            search.category = isSelected ? nil : item
        } label: {
            Text(item.displayName)
                .font(.body)
                .foregroundStyle(isSelected ? Theme.goodButton : .black)
                .padding(8)
                .background(isSelected ? Color.black : Theme.goodButton, in: Capsule())
                .overlay(Capsule().strokeBorder(Theme.goodButton, lineWidth: isSelected ? 2 : 0))
                .frame(minHeight: AccessibilityMetrics.minimumTapTarget)
                .contentShape(Capsule())
                .opacity(count == 0 && !isSelected ? Theme.dimmedOpacity : 1)
                .animation(.easeOut(duration: 0.2), value: count)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(item.displayName), \(count) \(count == 1 ? "place" : "places")")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityHint(isSelected ? "Shows every kind of place" : "Shows only \(item.displayName.lowercased())")
        .agentButton(
            "\(item.displayName) filter",
            hint: "\(count) \(count == 1 ? "place" : "places"); \(isSelected ? "press to show all places" : "press to show only these")",
            isSelected: isSelected
        ) {
            search.category = isSelected ? nil : item
        }
    }

    /// Matching places, then "Showing 3 of 24 places".
    private var resultsList: some View {
        VStack(alignment: .leading, spacing: 16) {
            ForEach(search.results) { place in
                PlaceRow(place: place, highlight: search.settledQuery, distance: search.distanceText(to: place)) {
                    selectDestination(place)
                }
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
            if search.results.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    Text(search.settledQuery.isEmpty ? "No places match." : "No places match “\(search.settledQuery)”.")
                        .font(.body)
                        .foregroundStyle(Theme.textOffWhite)
                    AgentButton("Clear filters") { search.clearFilters() }
                        .buttonStyle(.pill(.outline, size: .compact))
                }
            } else {
                Text(search.location != nil ? "\(search.resultsSummary), nearest first" : search.resultsSummary)
                    .font(.body)
                    .foregroundStyle(Theme.textOffWhite)
                    .contentTransition(.numericText())
            }
        }
    }

    private func selectDestination(_ place: SamplePlace) {
        Haptics.play(.selection)
        router.push(.place(place, origin: search.origin.place))
    }

    // MARK: - Saved and recent

    private func sectionTitle(_ title: String) -> some View {
        Text(title)
            .font(.title3.weight(.semibold))
            .foregroundStyle(Theme.textOffWhite)
            .accessibilityAddTraits(.isHeader)
    }

    private func placeSection(
        _ title: String,
        places: [SamplePlace],
        isExpanded: Binding<Bool>,
        moreLabel: String
    ) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            sectionTitle(title)
            ForEach(isExpanded.wrappedValue ? places : Array(places.prefix(Self.collapsedCount))) { place in
                PlaceRow(place: place, distance: search.distanceText(to: place)) {
                    selectDestination(place)
                }
            }
            if places.count > Self.collapsedCount {
                Button {
                    isExpanded.wrappedValue.toggle()
                } label: {
                    HStack(spacing: 8) {
                        Text(isExpanded.wrappedValue ? "Fewer locations" : moreLabel)
                        Image(systemName: isExpanded.wrappedValue ? "chevron.up" : "chevron.down")
                            .accessibilityHidden(true)
                    }
                    .font(.body)
                    .foregroundStyle(Theme.textOffWhite)
                    .frame(minHeight: AccessibilityMetrics.minimumTapTarget)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .agentButton(isExpanded.wrappedValue ? "Fewer locations" : moreLabel) {
                    isExpanded.wrappedValue.toggle()
                }
            }
        }
    }
}

extension PlaceCategory {
    var systemImage: String {
        switch self {
        case .restaurants: "fork.knife"
        case .labeledPlaces: "building.2"
        case .parks: "tree"
        case .publicTransit: "tram"
        }
    }
}

private struct PlaceRow: View {
    let place: SamplePlace
    var highlight = ""
    var distance: String?
    var hint: String?
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(alignment: .top, spacing: 16) {
                PlaceThumbnail()
                VStack(alignment: .leading, spacing: 4) {
                    Text(highlightedName)
                        .font(.title3.weight(.semibold))
                        .multilineTextAlignment(.leading)
                    if place.recordedRouteCount > 0 {
                        Text(recordedRoutesText)
                            .font(.body)
                    }
                    RatingView(rating: place.rating, reviewCount: place.reviewCount)
                    if let distance {
                        Label(distance, systemImage: "figure.walk")
                            .font(.subheadline)
                            .foregroundStyle(Theme.lightGrey)
                    }
                }
                .foregroundStyle(Theme.textOffWhite)
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText)
        .accessibilityHint(hint ?? "")
        .accessibilityAddTraits(.isButton)
        .agentButton(place.name, hint: agentHint, action: action)
    }

    /// Distance and category, so the agent can tell "the closest cafe" from the rest.
    private var agentHint: String {
        ([place.category.displayName] + [distance].compactMap { $0 }).joined(separator: ", ")
    }

    /// The name with the letters that matched the search lit in cyan.
    private var highlightedName: AttributedString {
        var name = AttributedString(place.name)
        for range in PlaceSearchViewModel.matchedRanges(in: place.name, for: highlight) {
            guard let attributed = Range(range, in: name) else { continue }
            name[attributed].foregroundColor = Theme.cyan
            name[attributed].inlinePresentationIntent = .stronglyEmphasized
        }
        return name
    }

    private var recordedRoutesText: String {
        place.recordedRouteCount == 1 ? "1 recorded route" : "\(place.recordedRouteCount) recorded routes"
    }

    private var accessibilityText: String {
        var parts = [place.name]
        if let distance { parts.append(distance.replacingOccurrences(of: " · ", with: ", ")) }
        if place.recordedRouteCount > 0 { parts.append(recordedRoutesText) }
        parts.append("rated \(place.rating.formatted(.number.precision(.fractionLength(1)))) out of 5, \(place.reviewCount) reviews")
        return parts.joined(separator: ", ")
    }
}

#Preview {
    NavigationStack {
        PlaceSearchView()
    }
    .environment(AppRouter())
    .preferredColorScheme(.dark)
}
