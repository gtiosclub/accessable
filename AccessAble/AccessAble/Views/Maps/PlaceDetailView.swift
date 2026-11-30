import SwiftUI

/// Owner: Maps (2.x). A chosen place over the map: name, address, the route's facts as tags,
/// its steps, and how to start.
struct PlaceDetailView: View {
    @Environment(AppRouter.self) private var router
    let place: SamplePlace
    /// Picked in search; nil for My Location.
    var origin: SamplePlace?
    @State private var showsSteps = false

    var body: some View {
        ZStack(alignment: .bottom) {
            CampusMap()
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            ScrollView {
                BottomCard {
                    PlaceTitle(place: place)
                    FlowLayout(spacing: 10) {
                        RouteTag(text: "\(previewRoute.minutes) min walk")
                        ForEach(previewRoute.tags, id: \.self) { RouteTag(text: $0) }
                    }
                    .accessibilityElement(children: .combine)
                    StepsDisclosure(steps: previewRoute.steps, isExpanded: $showsSteps)

                    AgentButton("Start & Record New Route") {
                        Haptics.play(.success)
                        router.push(.trip(TripPlan(place: place, route: nil, isRecording: true, origin: origin)))
                    }
                    .buttonStyle(.pill(.destructive))
                    .accessibilityHint("Starts walking and saves the route you take")

                    if place.recordedRouteCount > 0 {
                        AgentButton("Start Recorded Route") { chooseRoutes(.recorded) }
                            .buttonStyle(.pill(.primary))
                    }
                    AgentButton("Start New Route") { chooseRoutes(.new) }
                        .buttonStyle(.pill(.primary))
                    AgentButton("Back") { router.pop() }
                        .buttonStyle(.pill(.outline))
                }
            }
            .defaultScrollAnchor(.bottom)
            .scrollBounceBehavior(.basedOnSize)
            // Carries the card's black under the home indicator, where the scroll content stops.
            .background {
                VStack(spacing: 0) {
                    Spacer()
                    Color.black.frame(height: 100)
                }
                .ignoresSafeArea(edges: .bottom)
            }
        }
        .toolbar(.hidden, for: .navigationBar)
        .accessibilityAction(.escape) { router.pop() }
    }

    /// The recorded route when there is one, otherwise the quickest new one.
    private var previewRoute: SampleRoute {
        SampleContent.routes(to: place, mode: place.recordedRouteCount > 0 ? .recorded : .new)[0]
    }

    /// Start Route → Success, as for every Start button.
    private func chooseRoutes(_ mode: RoutePlanMode) {
        Haptics.play(.success)
        router.push(.routes(place, mode, origin: origin))
    }
}

/// Bulleted route steps, as inside the Steps box.
struct RouteStepsList: View {
    let steps: [SampleRouteStep]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(steps, id: \.self) { step in
                bullet(step.text)
                ForEach(step.details, id: \.self) { detail in
                    bullet(detail).padding(.leading, 16)
                }
            }
        }
        .font(.body)
        .foregroundStyle(Theme.textOffWhite)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Route steps")
    }

    private func bullet(_ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(verbatim: "•").accessibilityHidden(true)
            Text(text)
        }
        .padding(.leading, 8)
    }
}

#Preview {
    NavigationStack {
        PlaceDetailView(place: SampleContent.places[0])
    }
    .environment(AppRouter())
    .preferredColorScheme(.dark)
}
