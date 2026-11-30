import SwiftUI

/// Owner: Maps. The route choices pushed from Settings; each is a preference, not a guarantee.
struct RoutePreferencesView: View {
    @State private var viewModel: RoutePreferencesViewModel

    init(store: RoutePreferencesStore) {
        _viewModel = State(initialValue: RoutePreferencesViewModel(store: store))
    }

    var body: some View {
        @Bindable var viewModel = viewModel
        ScrollView {
            VStack(alignment: .leading, spacing: 36) {
                SettingsSection("Route Preferences") {
                    SettingsGroup {
                        ForEach(Self.toggles, id: \.title) { toggle in
                            SettingsToggleRow(
                                toggle.title,
                                isOn: $viewModel.preferences[dynamicMember: toggle.keyPath],
                                hint: "Routes \(toggle.effect) when there's another way. Takes effect on your next route."
                            )
                        }
                    }
                    SettingsSubsection("Walking speed",
                                       description: "Routes are timed for this pace, as an estimate.") {
                        VStack(spacing: 0) {
                            ForEach(Array(Self.speeds.enumerated()), id: \.offset) { index, speed in
                                if index > 0 { SettingsSeparator() }
                                SettingsChoiceRow(speed.label, isSelected: viewModel.preferences.walkingSpeed == speed.value) {
                                    viewModel.preferences.walkingSpeed = speed.value
                                }
                            }
                        }
                        .background(Theme.darkGrey)
                        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                        .accessibilityElement(children: .contain)
                    }
                    Text("AccessAble can't yet avoid escalators, curbs or rough surfaces.")
                        .font(.callout)
                        .foregroundStyle(Theme.textOffWhite.opacity(0.8))
                        .padding(.horizontal, 8)
                }
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 16)
        }
        .background(Color.black.ignoresSafeArea())
        .environment(\.colorScheme, .dark)
        .navigationTitle("Route Preferences")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .task { await viewModel.listen() }
    }

    private static let speeds: [(label: String, value: RoutePreferences.WalkingSpeed)] = [
        ("Slow", .slow), ("Normal", .normal), ("Fast", .fast),
    ]

    private struct PreferenceToggle {
        let title: String
        let keyPath: WritableKeyPath<RoutePreferences, Bool>
        /// Completes "Routes … when there's another way."
        let effect: String
    }

    private static let toggles = [
        PreferenceToggle(title: "Avoid stairs", keyPath: \.avoidStairs, effect: "go around stairs"),
        PreferenceToggle(title: "Avoid elevators", keyPath: \.avoidElevators, effect: "go around elevators"),
        PreferenceToggle(title: "Avoid steep hills", keyPath: \.avoidSteepHills, effect: "go around steep hills"),
        PreferenceToggle(title: "Prefer well-lit paths", keyPath: \.preferWellLit, effect: "favor paths mapped as lit"),
        PreferenceToggle(title: "Prefer footpaths and sidewalks", keyPath: \.preferFootpaths,
               effect: "favor footpaths and sidewalks"),
        PreferenceToggle(title: "Avoid alleys and driveways", keyPath: \.avoidAlleysAndDriveways,
               effect: "go around alleys and driveways"),
        PreferenceToggle(title: "Avoid parking lots and service roads", keyPath: \.avoidServiceRoads,
               effect: "go around parking lots and service roads"),
        PreferenceToggle(title: "Avoid unpaved paths", keyPath: \.avoidUnpavedPaths, effect: "go around unpaved paths"),
    ]
}

#Preview {
    NavigationStack {
        RoutePreferencesView(store: AppServices.preview.routePreferences)
    }
}
