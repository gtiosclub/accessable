import SwiftUI

/// Owner: Maps (2.x). A chosen place: name, address, the real walking route to it (summary
/// and steps), and how to start.
struct PlaceDetailView: View {
    @Environment(AppViewModel.self) private var app
    @Environment(AppRouter.self) private var router
    /// What the route and trip screens take. For a place from search, made from the destination.
    let place: SamplePlace
    /// Picked in search; nil for My Location.
    var origin: SamplePlace?
    private let savedPlaceID: UUID?
    @State private var details: PlaceDetailViewModel
    @State private var showsSaveAlert = false
    @State private var saveLabel = ""
    @State private var showsRenameAlert = false
    @State private var renameLabel = ""

    /// A sample or recent place. Its coordinate is real, so its route is too.
    init(place: SamplePlace, origin: SamplePlace? = nil, services: AppServices) {
        let destination = Destination(
            name: place.name,
            coordinate: GeoCoordinate(latitude: place.latitude, longitude: place.longitude),
            address: place.address.isEmpty ? nil : place.address
        )
        self.place = place
        self.origin = origin
        self.savedPlaceID = nil
        _details = State(initialValue: PlaceDetailViewModel(destination: destination, services: services))
    }

    /// A real place picked from search results.
    init(destination: Destination, origin: SamplePlace? = nil, services: AppServices) {
        place = SamplePlace(destination: destination)
        self.origin = origin
        self.savedPlaceID = nil
        _details = State(initialValue: PlaceDetailViewModel(destination: destination, services: services))
    }

    /// A place previously saved by the user.
    init(savedPlace: SavedPlace, origin: SamplePlace? = nil, services: AppServices) {
        place = savedPlace.asSamplePlace()
        self.origin = origin
        self.savedPlaceID = savedPlace.id
        _details = State(initialValue: PlaceDetailViewModel(destination: savedPlace.destination, services: services))
    }

    private var savedPlace: SavedPlace? {
        if let savedPlaceID, let match = app.savedPlacesStore.savedPlace(id: savedPlaceID) {
            return match
        }
        return app.savedPlacesStore.savedPlace(matching: details.destination)
    }

    var body: some View {
        RouteMapCardLayout(details: details, origin: origin) {
            PlaceHeaderPhoto(name: details.destination.name, coordinate: details.destination.coordinate)
            if let saved = savedPlace, let label = saved.label {
                Label(label, systemImage: "bookmark.fill")
                    .font(.title2.bold())
                    .foregroundStyle(Theme.cyan)
                    .accessibilityAddTraits(.isHeader)
                Text(details.destination.name)
                    .font(.headline)
            } else {
                Text(details.destination.name)
                    .font(.title2.bold())
                    .accessibilityAddTraits(.isHeader)
            }
            if let address = details.destination.address {
                Text(address)
                    .font(.subheadline.weight(.semibold))
            }
            Label("From: \(origin?.displayName ?? "My Location")", systemImage: origin == nil ? "location.fill" : "circle.inset.filled")
                .font(.subheadline)
                .accessibilityLabel("From \(origin?.displayName ?? "my location")")
            RoutePreview(details: details, origin: origin)
                .padding(.top, 4)
            VStack(spacing: 14) {
                if place.recordedRouteCount > 0 {
                    AgentButton("Start Recorded Route") { chooseRoutes(.recorded) }
                        .buttonStyle(.pill(.primary))
                }
                AgentButton("Start New Route") { chooseRoutes(.new, planned: details.plannedRoute) }
                    .buttonStyle(.pill(.primary))

                if let saved = savedPlace {
                    savedStatusButton(for: saved)
                } else {
                    AgentButton("Save place") {
                        saveLabel = ""
                        showsSaveAlert = true
                    }
                    .buttonStyle(.pill(.outline))
                    .accessibilityHint("Saves this place with an optional label like Home or Class")
                }

                AgentButton("Back") { router.pop() }
                    .buttonStyle(.pill(.outline))
            }
            .padding(.top, 8)
        }
        .toolbar(.hidden, for: .navigationBar)
        .accessibilityAction(.escape) { router.pop() }
        // route failed is spoken as on the Trip screen; route ready adds the summary
        .announcesRoute(details.planner) { details.routeReadyAnnouncement }
        .task { await details.start() }
        .alert("Save place", isPresented: $showsSaveAlert) {
            TextField("Label, e.g. Home or Class", text: $saveLabel)
            AgentButton("Save") {
                let saved = app.savedPlacesStore.save(
                    destination: details.destination,
                    label: saveLabel,
                    category: place.category
                )
                AccessibilityNotification.Announcement("Saved \(saved.displayName)").post()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Add an optional label like Home or Class, or leave blank to save as \(details.destination.name).")
        }
        .alert("Rename saved place", isPresented: $showsRenameAlert) {
            TextField("Label, e.g. Home or Class", text: $renameLabel)
            AgentButton("Save") {
                guard let saved = savedPlace else { return }
                app.savedPlacesStore.rename(id: saved.id, to: renameLabel)
                let updatedName = app.savedPlacesStore.savedPlace(id: saved.id)?.displayName ?? saved.displayName
                AccessibilityNotification.Announcement("Renamed to \(updatedName)").post()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Leave blank to use \(details.destination.name).")
        }
    }

    private func savedStatusButton(for saved: SavedPlace) -> some View {
        Button {
            renameLabel = saved.label ?? saved.name
            showsRenameAlert = true
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "bookmark.fill")
                    .foregroundStyle(Theme.cyan)
                Text(saved.label.map { "Saved as \($0)" } ?? "Saved place")
                    .font(.headline)
                Spacer(minLength: 0)
                Text("Edit")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Theme.cyan)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .frame(minHeight: AccessibilityMetrics.minimumTapTarget)
            .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .strokeBorder(Theme.cyan.opacity(0.5), lineWidth: 1.5)
            )
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(saved.label.map { "Saved as \($0)" } ?? "Saved place")
        .accessibilityHint("Opens rename dialog. Use actions to rename or delete.")
        .accessibilityAddTraits(.isButton)
        .agentButton("Rename saved place", hint: saved.label.map { "saved as \($0)" }) {
            renameLabel = saved.label ?? saved.name
            showsRenameAlert = true
        }
        .accessibilityAction(named: "Rename") {
            renameLabel = saved.label ?? saved.name
            showsRenameAlert = true
        }
        .accessibilityAction(named: "Delete") {
            deleteSavedPlace(saved)
        }
        .contextMenu {
            Button("Rename", systemImage: "pencil") {
                renameLabel = saved.label ?? saved.name
                showsRenameAlert = true
            }
            Button("Delete", systemImage: "trash", role: .destructive) {
                deleteSavedPlace(saved)
            }
        }
    }

    private func deleteSavedPlace(_ saved: SavedPlace) {
        let deletedName = saved.displayName
        app.savedPlacesStore.delete(id: saved.id)
        AccessibilityNotification.Announcement("Deleted \(deletedName)").post()
    }

    /// Start Route → Success, as for every Start button.
    private func chooseRoutes(_ mode: RoutePlanMode, planned: PlannedRoute? = nil) {
        Haptics.play(.success)
        router.push(.routes(place, mode, origin: origin, planned: planned))
    }
}

/// The walking route to a place: its summary and the first few steps, or why it isn't
/// here yet (finding it, failed with Try again, location off). On place details and the
/// route picker.
struct RoutePreview: View {
    let details: PlaceDetailViewModel
    /// Picked in search; nil for My Location.
    var origin: SamplePlace?
    @State private var showsSteps = false

    var body: some View {
        if let summary = details.summary {
            VStack(alignment: .leading, spacing: 8) {
                Label(summary, systemImage: "figure.walk")
                    .font(.headline)
                if let note = details.backupNote {
                    Label(note, systemImage: "exclamationmark.triangle")
                        .font(.footnote)
                }
                if origin != nil {
                    Text("Walking directions start where you are.")
                        .font(.footnote)
                        .foregroundStyle(.white.opacity(0.7))
                }
                // The same drop-down as the route picker: "Steps", opening to the numbered list.
                StepsDisclosure(steps: details.steps, isExpanded: $showsSteps)
                    .padding(.top, 4)
            }
        } else if let message = details.errorMessage {
            VStack(alignment: .leading, spacing: 10) {
                Label(message, systemImage: "exclamationmark.triangle")
                AgentButton("Try again") { details.retry() }
                    .buttonStyle(.pill(.outline, size: .compact))
                    .accessibilityHint("Asks for the walking route again")
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.red.opacity(0.25), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        } else if details.needsLocationAccess {
            Label("Location is off. Turn it on in Settings to see the walking route.", systemImage: "location.slash.fill")
                .font(.subheadline)
        } else {
            HStack(spacing: 12) {
                ProgressView()
                    .tint(.white)
                Text("Finding a walking route…")
                    .font(.subheadline)
            }
            .accessibilityElement(children: .combine)
        }
    }
}

/// A route's steps, numbered: the first few, then "+ N more steps" to show every one in a scrollable list. On
/// place details and the route picker.
struct NumberedRouteSteps: View {
    let steps: [String]
    /// Every step in full, with no "+ N more steps" (inside the opened Steps drop-down).
    var showsAll = false

    /// Steps shown before "+ N more steps".
    private static let stepCount = 3
    /// "+ N more steps" was tapped: every step shows, in a scrollable list.
    @State private var isExpanded = false

    private func stepList(_ steps: [String]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(steps.enumerated()), id: \.offset) { index, step in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("\(index + 1).")
                        .monospacedDigit()
                        .accessibilityHidden(true)
                    Text(step)
                        .lineLimit(isExpanded || showsAll ? nil : 2)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .combine)
                .accessibilityLabel("Step \(index + 1), \(step)")
            }
        }
    }

    var body: some View {
        if showsAll {
            // The card around it already scrolls.
            stepList(steps)
                .font(.subheadline)
        } else {
            preview
        }
    }

    private var preview: some View {
        VStack(alignment: .leading, spacing: 6) {
            if isExpanded {
                // Every step, scrollable inside the card so the buttons below stay in reach.
                ScrollView {
                    stepList(steps)
                }
                .frame(maxHeight: 260)
                .scrollIndicators(.visible)
            } else {
                // A preview only, so the card fits under the title; the trip reads every step.
                stepList(Array(steps.prefix(Self.stepCount)))
            }
            let remaining = steps.count - Self.stepCount
            if remaining > 0 {
                Button {
                    Haptics.play(.selection)
                    withAnimation(.easeInOut(duration: 0.2)) { isExpanded.toggle() }
                } label: {
                    Label(isExpanded ? "Show fewer steps" : (remaining == 1 ? "+ 1 more step" : "+ \(remaining) more steps"),
                          systemImage: isExpanded ? "chevron.up" : "chevron.down")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Theme.cyan)
                        .frame(maxWidth: .infinity, minHeight: AccessibilityMetrics.minimumTapTarget, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(isExpanded ? "Show fewer steps" : (remaining == 1 ? "Show 1 more step" : "Show \(remaining) more steps"))
                .agentButton(isExpanded ? "Show fewer steps" : (remaining == 1 ? "Show 1 more step" : "Show \(remaining) more steps")) {
                    withAnimation(.easeInOut(duration: 0.2)) { isExpanded.toggle() }
                }
            }
        }
        .font(.subheadline)
    }
}

#if DEBUG
#Preview {
    NavigationStack {
        PlaceDetailView(place: MapsPreviewData.place, services: .preview)
    }
    .environment(AppViewModel.preview)
    .environment(AppRouter())
    .preferredColorScheme(.dark)
}
#endif

#Preview("From search") {
    NavigationStack {
        PlaceDetailView(destination: Destination(
            name: "Clough Undergraduate Learning Commons",
            coordinate: GeoCoordinate(latitude: 33.7746, longitude: -84.3964),
            address: "266 4th St NW, Atlanta, GA"
        ), services: .preview)
    }
    .environment(AppViewModel.preview)
    .environment(AppRouter())
    .preferredColorScheme(.dark)
}
