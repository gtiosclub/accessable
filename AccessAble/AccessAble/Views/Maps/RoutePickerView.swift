import SwiftUI

/// Owner: Maps (2.x). Steps through route options to a place, one card at a time.
///
/// A new route is the real walking route from Valhalla. Valhalla returns one, so there is one
/// option until preferences add another (such as fewest stairs); Last and Next show once there
/// is more than one. Pick Route hands that exact route to the trip. Recorded routes aren't
/// stored yet, so that mode says there are none.
struct RoutePickerView: View {
    @Environment(AppRouter.self) private var router
    let place: SamplePlace
    let mode: RoutePlanMode
    let origin: SamplePlace?
    @State private var details: PlaceDetailViewModel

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

    @ViewBuilder
    private var cardContent: some View {
        Text("Destination: \(place.name)")
            .font(.subheadline)
        switch mode {
        case .new: walkingRoute
        case .recorded: recordedRoute
        }
        AgentButton("Back") { router.pop() }
            .buttonStyle(.plain)
            .font(.subheadline)
            .frame(maxWidth: .infinity, minHeight: AccessibilityMetrics.minimumTapTarget)
    }

    // MARK: - New: the real route

    @ViewBuilder
    private var walkingRoute: some View {
        Text("Walking Route")
            .font(.title2.bold())
            .accessibilityAddTraits(.isHeader)
        RoutePreview(details: details, origin: origin)
            .padding(.top, 4)
        AgentButton("Pick Route") {
            guard let planned = details.plannedRoute else { return }
            Haptics.play(.success)
            router.push(.trip(TripPlan(place: place, route: nil, isRecording: false, origin: origin, plannedRoute: planned)))
        }
        .buttonStyle(.pill(.primary))
        .disabled(details.plannedRoute == nil)
        .opacity(details.plannedRoute == nil ? Theme.dimmedOpacity : 1)
        .accessibilityHint(details.plannedRoute == nil ? "Available once the route is found" : "Starts walking this route")
        .padding(.top, 8)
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
