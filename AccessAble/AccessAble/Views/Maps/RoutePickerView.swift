import SwiftUI

/// Owner: Maps (2.x). Steps through route options to a place, one card at a time.
///
/// A new route is the real walking route from Valhalla, which finds up to two alternatives in the
/// same request; Last / Next Route step through them, and are left out when there are none. Pick Route
/// hands that exact route to the trip. Recorded routes aren't stored yet, so that mode says
/// there are none.
struct RoutePickerView: View {
    @Environment(AppRouter.self) private var router
    let place: SamplePlace
    let mode: RoutePlanMode
    let origin: SamplePlace?
    @State private var details: PlaceDetailViewModel
    @State private var showsSteps = false

    /// - Parameter planned: The route the details screen already found, so it isn't asked for again.
    init(
        place: SamplePlace,
        mode: RoutePlanMode,
        origin: SamplePlace? = nil,
        planned: PlannedRoute? = nil,
        services: AppServices
    ) {
        self.place = place
        self.mode = mode
        self.origin = origin
        let destination = planned?.destination ?? Destination(
            name: place.name,
            coordinate: GeoCoordinate(latitude: place.latitude, longitude: place.longitude),
            address: place.address.isEmpty ? nil : place.address
        )
        _details = State(initialValue: PlaceDetailViewModel(destination: destination, services: services, planned: planned))
    }

    var body: some View {
        Group {
            if mode == .new {
                RouteMapCardLayout(details: details, origin: origin) { cardContent }
            } else {
                ZStack(alignment: .bottom) {
                    CameraBackdrop()
                    ScrollView {
                        BottomCard { cardContent }
                            .foregroundStyle(.white)
                    }
                    .defaultScrollAnchor(.bottom)
                    .scrollBounceBehavior(.basedOnSize)
                    .blackToBottomEdge()
                }
            }
        }
        .toolbar(.hidden, for: .navigationBar)
        .accessibilityAction(.escape) { router.pop() }
        .modifier(RealRouteModifier(details: details, isActive: mode == .new))
    }

    /// Figma "choice": the place, the route's labels, its steps in a drop-down, Pick Route, then Last / Next Route
/// when there is more than one route.
    @ViewBuilder
    private var cardContent: some View {
        PlaceTitle(place: place)
        switch mode {
        case .new: walkingRoute
        case .recorded: recordedRoute
        }
        // Not in the Figma frame, but with the navigation bar hidden this is the only way back.
        // An outlined pill, as on place details.
        AgentButton("Back") { router.pop() }
            .buttonStyle(.pill(.outline))
    }

    // MARK: - New: the real route

    @ViewBuilder
    private var walkingRoute: some View {
        if details.route != nil {
            FlowLayout(spacing: 10) {
                ForEach(details.routeTags, id: \.self) { RouteTag(text: $0) }
            }
            // The labels are short; VoiceOver reads the full summary (turns, crosswalks, reports) instead.
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(details.summary ?? details.routeTags.joined(separator: ", "))
            if let note = details.backupNote {
                Label(note, systemImage: "exclamationmark.triangle")
                    .font(.footnote)
                    .foregroundStyle(Theme.textOffWhite)
            }
            if origin != nil {
                Text("Walking directions start where you are.")
                    .font(.footnote)
                    .foregroundStyle(.white.opacity(0.7))
            }
            StepsDisclosure(steps: details.steps, isExpanded: $showsSteps)
        } else {
            // Finding the route, location off, or failed with Try again.
            RoutePreview(details: details, origin: origin)
        }

        AgentButton("Pick Route") {
            guard let planned = details.plannedRoute else { return }
            Haptics.play(.success)
            router.push(.trip(TripPlan(place: place, route: nil, isRecording: false, origin: origin, plannedRoute: planned)))
        }
        .buttonStyle(.pill(.primary))
        .disabled(details.plannedRoute == nil)
        .accessibilityHint(details.plannedRoute == nil ? "Available once the route is found" : "Starts walking this route")

        // Only when the routing service found other routes.
        if details.routeChoices.count > 1 {
            HStack(spacing: 16) {
                AgentButton("Last Route") { showRoute(details.selectedRouteIndex - 1) }
                    .buttonStyle(.pill(.outline))
                    .disabled(!details.hasPreviousRoute)
                AgentButton("Next Route") { showRoute(details.selectedRouteIndex + 1) }
                    .buttonStyle(.pill(.primary))
                    .disabled(!details.hasNextRoute)
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel(details.routePosition ?? "")
        }
    }

    private func showRoute(_ index: Int) {
        Haptics.play(.selection)
        details.showRoute(at: index)
        if let position = details.routePosition {
            let labels = details.routeTags.joined(separator: ", ")
            AccessibilityNotification.Announcement("\(position): \(labels)").post()
        }
    }

    // MARK: - Recorded

    private var recordedRoute: some View {
        Text("No recorded routes yet")
            .font(.title2.bold())
            .accessibilityAddTraits(.isHeader)
    }
}

/// Finds the real route and speaks when it arrives or fails; nothing for recorded routes.
private struct RealRouteModifier: ViewModifier {
    let details: PlaceDetailViewModel
    let isActive: Bool

    func body(content: Content) -> some View {
        if isActive {
            content
                .announcesRoute(details.planner) { details.routeReadyAnnouncement }
                .task { await details.start() }
        } else {
            content
        }
    }
}

#if DEBUG
#Preview {
    NavigationStack {
        RoutePickerView(place: MapsPreviewData.place, mode: .new, services: .preview)
    }
    .environment(AppRouter())
    .preferredColorScheme(.dark)
}
#endif
