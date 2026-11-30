import SwiftUI

/// Decides between onboarding and the main app.
struct RootView: View {
    @Environment(AppViewModel.self) private var app
    /// On from the first frame so the landing page doesn't flash first; only drawn when the
    /// app opened straight into the main flow, and turned off for good after launch.
    @State private var showsWelcomeBack = true

    /// How long "Welcome back" stays before the landing page shows.
    static let welcomeBackDuration: Duration = .seconds(1.5)

    var body: some View {
        Group {
            if app.hasCompletedOnboarding {
                MainFlowView()
            } else {
                OnboardingView()
            }
        }
        .overlay {
            if showsWelcomeBack, app.hasCompletedOnboarding {
                WelcomeBackView()
                    .onTapGesture { hideWelcomeBack() }
                    .transition(.opacity)
            }
        }
        .task {
            guard showsWelcomeBack else { return }
            guard app.hasCompletedOnboarding else {
                showsWelcomeBack = false
                return
            }
            try? await Task.sleep(for: Self.welcomeBackDuration)
            hideWelcomeBack()
        }
        // The redesign is dark throughout; this also keeps the status bar light.
        .preferredColorScheme(.dark)
    }

    private func hideWelcomeBack() {
        withAnimation(.easeOut(duration: 0.3)) { showsWelcomeBack = false }
    }
}

/// Landing page and everything pushed from it.
struct MainFlowView: View {
    @Environment(AppViewModel.self) private var app
    @State private var router = AppRouter()
    private let intents = IntentsModel.shared

    var body: some View {
        @Bindable var router = router
        NavigationStack(path: $router.path) {
            LandingView()
                .navigationDestination(for: AppRoute.self) { route in
                    destination(for: route)
                }
        }
        .environment(router)
        .onChange(of: intents.pending, initial: true) { _, destination in
            guard let destination else { return }
            router.path = [.feature(destination)]
            intents.pending = nil
        }
    }

    @ViewBuilder
    private func destination(for route: AppRoute) -> some View {
        switch route {
        case .search:
            PlaceSearchView(services: app.services)
        case .place(let place, let origin):
            PlaceDetailView(place: place, origin: origin)
        case .routes(let place, let mode, let origin):
            RoutePickerView(place: place, mode: mode, origin: origin)
        case .trip(let plan):
            ActiveTripView(plan: plan, services: app.services)
        case .settings:
            SettingsView(app: app)
        case .callHelp:
            CallHelpView()
        case .chat(let volunteer):
            VolunteerChatView(volunteer: volunteer)
        case .developerTools:
            DeveloperToolsView()
        case .feature(.scene):
            LiveSceneView(services: app.services, mode: .walk)
        case .feature(.trip):
            TripView(services: app.services)
        }
    }
}

#Preview {
    RootView()
        .environment(AppViewModel.preview)
}
