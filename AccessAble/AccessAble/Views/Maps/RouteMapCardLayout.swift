import SwiftUI

/// Owner: Maps (2.x). The same satellite `CampusMap` the trip uses, with the walking route to a place, behind a
/// `BottomCard`. On place details and the route picker, so the route can be seen before it is picked. The card is
/// only as tall as it needs (up to most of the screen; past that it scrolls), so the map above it stays usable.
struct RouteMapCardLayout<Card: View>: View {
    let details: PlaceDetailViewModel
    /// Picked in search; nil for My Location.
    var origin: SamplePlace?
    @ViewBuilder let card: Card

    /// Height of the card's content, measured so the scroll view around it is no taller.
    @State private var cardHeight: CGFloat = 0
    /// The card never covers more of the screen than this.
    private static var maximumCardFraction: CGFloat { 0.7 }
    /// The map runs under the card's rounded top corners.
    private static var cornerOverlap: CGFloat { 40 }

    var body: some View {
        GeometryReader { geometry in
            let cardShown = min(cardHeight, geometry.size.height * Self.maximumCardFraction)
            ZStack(alignment: .bottom) {
                Color.black.ignoresSafeArea()
                CampusMap(
                    routeLine: details.route?.coordinates.map(\.clCoordinate),
                    destination: details.destination,
                    accessibilityLabel: mapLabel,
                    framesRoute: true
                )
                .padding(.bottom, max(0, cardShown - Self.cornerOverlap))
                ScrollView {
                    BottomCard { card }
                        .foregroundStyle(.white)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { cardHeight = $0 }
                }
                .defaultScrollAnchor(.bottom)
                .scrollBounceBehavior(.basedOnSize)
                .blackToBottomEdge()
                .frame(height: cardShown)
            }
        }
    }

    private var mapLabel: String {
        guard details.route != nil else { return "Map of where you are" }
        let from = origin?.displayName ?? "your location"
        return "Map of the walking route from \(from) to \(details.destination.name)"
    }
}
