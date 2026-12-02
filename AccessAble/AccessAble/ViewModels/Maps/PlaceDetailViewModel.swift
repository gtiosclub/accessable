import Foundation
import Observation
import UIKit

/// Owner: Maps (2.x). State for a place's details and the route picker: the place's name and
/// address, and the real walking route to it from where the user is: its summary and steps.
///
/// The route comes from `TripViewModel`, which already picks a good enough GPS fix to start
/// from, asks the routing service, and reports failures. This only formats what it found.
@MainActor
@Observable
final class PlaceDetailViewModel {
    let destination: Destination
    /// Finds the route. Kept so its retry and error rules aren't copied here.
    let planner: TripViewModel
    @ObservationIgnored private let distanceSettings: DistanceSettings
    /// Read when a route first arrives, so tests can avoid parsing the bundled file.
    @ObservationIgnored private let campusCrossings: @Sendable () -> [CampusCrossing]
    /// What each route involves, counted once per route rather than on every read of `summary`.
    @ObservationIgnored private var counted: [NavigationRoute: RouteSummary] = [:]
    /// Which of `routeChoices` the route picker shows.
    private(set) var selectedRouteIndex = 0

    /// `planned` is a route an earlier screen found; without it one is asked for. `isVoiceOverRunning` decides who
    /// says a report the route passes: VoiceOver reads the route-ready summary, which says it, while the app's own
    /// speech, used without VoiceOver, hears only the planner's warning. Never both, so it isn't said twice.
    init(
        destination: Destination,
        services: AppServices,
        planned: PlannedRoute? = nil,
        campusCrossings: @escaping @Sendable () -> [CampusCrossing] = { CampusCrossings.all },
        isVoiceOverRunning: @escaping @MainActor () -> Bool = { UIAccessibility.isVoiceOverRunning }
    ) {
        self.destination = destination
        planner = TripViewModel(services: services, warnsOfPassedReports: { !isVoiceOverRunning() })
        distanceSettings = services.distanceSettings
        self.campusCrossings = campusCrossings
        if let planned { planner.use(planned) }
    }

    /// The route found, to hand on so the next screen walks this exact route. With a route other than the first
    /// picked, it is that route, without alternatives.
    var plannedRoute: PlannedRoute? {
        guard var planned = planner.plannedRoute, let route else { return nil }
        if route != planned.route {
            planned.route = route
            planned.alternatives = []
        }
        return planned
    }

    /// Every route found: the ones that keep to the user's preferences first (the design's "recommend routes that
    /// fit"), otherwise in the routing service's order.
    var routeChoices: [NavigationRoute] {
        guard let first = planner.route else { return [] }
        let all = [first] + planner.alternativeRoutes
        let fitting = all.filter { RouteSummary.preferenceWarnings(on: $0, preferences: preferences).isEmpty }
        return fitting + all.filter { !fitting.contains($0) }
    }

    /// The route shown: the picked one of `routeChoices`.
    var route: NavigationRoute? {
        let choices = routeChoices
        guard !choices.isEmpty else { return nil }
        return choices[min(selectedRouteIndex, choices.count - 1)]
    }

    var hasPreviousRoute: Bool { selectedRouteIndex > 0 }
    var hasNextRoute: Bool { selectedRouteIndex < routeChoices.count - 1 }

    func showRoute(at index: Int) {
        selectedRouteIndex = min(max(index, 0), max(routeChoices.count - 1, 0))
    }

    /// "Route 2 of 3", while there is more than one.
    var routePosition: String? {
        let count = routeChoices.count
        return count > 1 ? "Route \(selectedRouteIndex + 1) of \(count)" : nil
    }
    var errorMessage: String? { planner.routeErrorMessage }
    var needsLocationAccess: Bool {
        switch planner.locationAuthorization {
        case .denied, .restricted: true
        case .notDetermined, .authorized: false
        }
    }

    /// Waiting for a location fix or for the routing service.
    var isLoading: Bool { route == nil && errorMessage == nil && !needsLocationAccess }

    /// "About 6 minutes, 450 feet. 3 turns, 2 crosswalks.", in the user's units, read each
    /// time so a change in Settings shows at once.
    var summary: String? {
        guard let route else { return nil }
        return summary(of: route).text(distances: distanceSettings.formatter, preferences: preferences)
    }

    /// The route card's labels (Figma "choice"): "16 min walk", "No Stairs", "Recommended"… Recommended means the
    /// route keeps to every preference it can be checked against (stairs and elevators); an Apple Maps backup
    /// route knows nothing of stairs, so it says so instead.
    var routeTags: [String] {
        guard let route else { return [] }
        let counts = summary(of: route)
        let minutes = max(1, Int((counts.duration / 60).rounded()))
        var tags = ["\(minutes) min walk"]
        if route.source == .appleMaps {
            tags.append("Backup Directions")
            return tags
        }
        if RouteSummary.preferenceWarnings(on: route, preferences: preferences).isEmpty {
            tags.insert("Recommended", at: 0)
        }
        // Compared with the other routes, as in the design ("More Stairs").
        let others = routeChoices.filter { $0 != route }.map { summary(of: $0) }
        if !others.isEmpty {
            if others.allSatisfy({ counts.duration < $0.duration }) { tags.append("Fastest") }
            if others.contains(where: { $0.stairs < counts.stairs }) {
                tags.append("More Stairs")
            } else if counts.stairs > 0, others.contains(where: { $0.stairs > counts.stairs }) {
                tags.append("Fewer Stairs")
            }
        }
        tags.append(counts.stairs == 0 ? "No Stairs" : (counts.stairs == 1 ? "1 Flight of Stairs" : "\(counts.stairs) Flights of Stairs"))
        if counts.elevators > 0 { tags.append(counts.elevators == 1 ? "Elevator" : "\(counts.elevators) Elevators") }
        if counts.crosswalks > 0 { tags.append(counts.crosswalks == 1 ? "1 Crosswalk" : "\(counts.crosswalks) Crosswalks") }
        return tags
    }

    /// From the planner, not `plannedRoute`, which depends on the routes this orders.
    private var preferences: RoutePreferences { planner.plannedRoute?.preferences ?? RoutePreferences() }

    private func summary(of route: NavigationRoute) -> RouteSummary {
        if let known = counted[route] { return known }
        let summary = RouteSummary(route: route, crossings: RouteCrossings.along(route, crossings: campusCrossings()))
        // only this screen's few routes are kept
        if counted.count > 8 { counted = [:] }
        counted[route] = summary
        return summary
    }

    /// Shown with an Apple Maps route, which knows nothing of stairs.
    var backupNote: String? {
        route?.source == .appleMaps ? "Backup directions: may include stairs." : nil
    }

    /// Posted once when the route arrives, so the user knows Start is there and what the walk
    /// involves.
    var routeReadyAnnouncement: String? {
        guard let summary else { return nil }
        let count = routeChoices.count
        return count > 1 ? "Route ready. \(count) routes found. \(summary)" : "Route ready. \(summary)"
    }

    /// What each step says, in order, without the compass direction of the first, which the trip doesn't say either.
    var steps: [String] { route?.steps.map { RouteStep.withoutCompassDirection($0.spokenInstruction) } ?? [] }

    /// Asks for the route, then follows location until cancelled. A route found earlier is
    /// kept when the screen comes back.
    func start() async {
        if planner.destination == nil { planner.setDestination(destination) }
        await planner.start()
    }

    func retry() {
        selectedRouteIndex = 0
        planner.retryRoute()
    }
}
