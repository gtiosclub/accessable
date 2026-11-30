import SwiftUI

/// Owner: Maps (2.x). Steps through route options to a place, one card at a time, over the map.
struct RoutePickerView: View {
    @Environment(AppRouter.self) private var router
    let place: SamplePlace
    let routes: [SampleRoute]
    let origin: SamplePlace?
    @State private var index = 0
    @State private var showsSteps = false

    init(place: SamplePlace, mode: RoutePlanMode, origin: SamplePlace? = nil) {
        self.place = place
        self.origin = origin
        self.routes = SampleContent.routes(to: place, mode: mode)
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            CampusMap()
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            ScrollView {
                BottomCard {
                    VStack(alignment: .leading, spacing: 8) {
                        PlaceTitle(place: place)
                        FlowLayout(spacing: 10) {
                            RouteTag(text: route.isRecorded ? "\(route.minutes) min walk" : "\(route.minutes) mins")
                            ForEach(route.tags, id: \.self) { RouteTag(text: $0) }
                        }
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(routeSummary)
                    }
                    StepsDisclosure(steps: route.steps, isExpanded: $showsSteps)

                    AgentButton("Pick Route") {
                        Haptics.play(.success)
                        router.push(.trip(TripPlan(place: place, route: route, isRecording: false, origin: origin)))
                    }
                    .buttonStyle(.pill(.primary))
                    .accessibilityHint("Starts walking this route")

                    HStack(spacing: 16) {
                        AgentButton("Last Route") { pick(index - 1) }
                            .buttonStyle(.pill(.outline))
                            .disabled(index == 0)
                        AgentButton("Next Route") { pick(index + 1) }
                            .buttonStyle(.pill(.primary))
                            .disabled(index == routes.count - 1)
                    }

                    // Not in the Figma frame, but with the navigation bar hidden this is the only way back.
                    AgentButton("Back") { router.pop() }
                        .buttonStyle(.plain)
                        .font(.body)
                        .foregroundStyle(Theme.textOffWhite)
                        .frame(maxWidth: .infinity, minHeight: AccessibilityMetrics.minimumTapTarget)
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
        .onChange(of: index) {
            AccessibilityNotification.Announcement(routeSummary).post()
        }
    }

    private var route: SampleRoute { routes[index] }

    private func pick(_ newIndex: Int) {
        Haptics.play(.selection)
        index = newIndex
    }

    /// "Route 1 of 3: Fastest Route, 16 minute walk, Fastest, More Stairs"
    private var routeSummary: String {
        let title = route.isRecorded ? "Recorded Route: \(route.title)" : route.title
        let facts = (["\(route.minutes) minute walk"] + route.tags.filter { $0 != "Recorded Route" }).joined(separator: ", ")
        return "Route \(index + 1) of \(routes.count): \(title), \(facts)"
    }
}

#Preview {
    NavigationStack {
        RoutePickerView(place: SampleContent.places[0], mode: .new)
    }
    .environment(AppRouter())
    .preferredColorScheme(.dark)
}
