import Foundation
import Testing
@testable import AccessAble

@MainActor
struct SearchDistanceSortTests {
    private let here = GeoCoordinate(latitude: 33.7756, longitude: -84.3963)
    private func north(_ metres: Double) -> GeoCoordinate {
        GeoCoordinate(latitude: here.latitude + metres / 111_000, longitude: here.longitude)
    }

    @Test func nearestComesFirstAndUnknownPlacesFollowInTheirOwnOrder() {
        let results = [
            SearchSuggestion(title: "Far", subtitle: "", coordinate: north(900)),
            SearchSuggestion(title: "Unknown A", subtitle: ""),
            SearchSuggestion(title: "Near", subtitle: "", coordinate: north(50)),
            SearchSuggestion(title: "Unknown B", subtitle: ""),
            SearchSuggestion(title: "Middle", subtitle: "", coordinate: north(300)),
        ]
        let sorted = PlaceSearchViewModel.sortedByDistance(results, from: here, coordinate: \.coordinate)
        #expect(sorted.map(\.title) == ["Near", "Middle", "Far", "Unknown A", "Unknown B"])
    }

    @Test func withoutAnOriginTheOrderIsKept() {
        let results = [
            SearchSuggestion(title: "Far", subtitle: "", coordinate: north(900)),
            SearchSuggestion(title: "Near", subtitle: "", coordinate: north(50)),
        ]
        let sorted = PlaceSearchViewModel.sortedByDistance(results, from: nil, coordinate: \.coordinate)
        #expect(sorted.map(\.title) == ["Far", "Near"])
    }
}
