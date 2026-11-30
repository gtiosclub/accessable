import SwiftUI

/// Owner: User Interaction (3.3 / 3.4). The Settings page, as in the high-fi Figma "settings!" frame.
struct SettingsView: View {
    @State private var viewModel: SettingsViewModel
    @State private var isConfirmingReset = false
    @State private var signOutError: String?
    @Environment(\.dismiss) private var dismiss
    @Environment(AppViewModel.self) private var app

    /// Set during onboarding: the back button moves on to the next step.
    private let onDone: (() -> Void)?

    init(app: AppViewModel, onDone: (() -> Void)? = nil) {
        _viewModel = State(initialValue: SettingsViewModel(app: app))
        self.onDone = onDone
    }

    private func done() {
        if let onDone { onDone() } else { dismiss() }
    }

    /// The Figma annotations, shown under each setting when "Include Settings Descriptions" is on.
    private func described(_ text: String) -> String? {
        viewModel.preferences.includesSettingsDescriptions ? text : nil
    }

    var body: some View {
        @Bindable var viewModel = viewModel
        ScrollView {
            VStack(alignment: .leading, spacing: 36) {
                SettingsSection("Basics", spacing: 8) {
                    SettingsGroup {
                        SettingsToggleRow("Haptics",
                                          description: described("Feel vibrations for turns, hazards, crossings, and more."),
                                          isOn: channelBinding(.haptics), large: true)
                        SettingsToggleRow("Speech Sounds",
                                          description: described("Speech turned on for all announcements"),
                                          isOn: channelBinding(.speech), large: true)
                        SettingsToggleRow("Phone Aiming Help",
                                          description: described("AI estimates which way the user should move their phone to get more information on camera."),
                                          isOn: $viewModel.preferences.phoneAimingHelp, large: true)
                        SettingsToggleRow("Point to Scan",
                                          description: described("Hold your phone flat on the home screen and turn to hear what's around you."),
                                          isOn: $viewModel.preferences.pointToScan, large: true)
                        // Sets Distance Units, which trips and camera speech both follow.
                        SettingsToggleRow("Use Metric for Distance",
                                          description: described("American unit will be used if not selected."),
                                          isOn: metricBinding, large: true)
                        SettingsToggleRow("Use Time for Distance",
                                          description: described("Estimates the time it takes to walk a certain distance when giving directions."),
                                          isOn: $viewModel.preferences.usesTimeForDistance, large: true)
                    }
                }

                SettingsSection("Obstacle Warnings") {
                    obstacleWarningControls
                }

                SettingsSection("Navigation Info Output") {
                    SettingsSubsection(
                        "Auto Repeat Announcements",
                        description: described("Choose how many times directions and non-hazard related announcements repeat as you approach them. Safety alerts have 1 minimum repetition regardless.")
                    ) {
                        autoRepeatChoices
                    }
                    topicToggles("Prioritized information", list: .prioritized, topics: Self.prioritizedTopics,
                                 description: described("Choose which type of information gets announced first when multiple information outputs at the same time."))
                }

                SettingsSection("Information Types") {
                    topicToggles("Unprompted Announcements", list: .unprompted, topics: InfoTopic.allCases,
                                 description: described("Choose which type of information gets announced automatically."))
                    topicToggles("Prompted Announcements", list: .prompted, topics: InfoTopic.allCases,
                                 description: described("Choose which type of information the AI Agent outputs when you click on “Describe My Surroundings” button."))
                }

                SettingsSection("Voice Assistant") {
                    voiceAssistantCard
                }

                SettingsSection("Advanced") {
                    SettingsGroup {
                        SettingsLinkRow("Route Preferences", hint: "Stairs, hills, lighting and walking speed for your routes") {
                            RoutePreferencesView(store: app.services.routePreferences)
                        }
                        SettingsLinkRow("Developer Tools", hint: "Camera guidance, live detection, and trip screens for testing") {
                            DeveloperToolsView()
                        }
                        SettingsLinkRow("Credits", hint: "OpenStreetMap, Stadia Maps and Apple Maps") {
                            CreditsView()
                        }
                    }
                    SettingsGroup {
                        SettingsToggleRow("Include Settings Descriptions",
                                          isOn: $viewModel.preferences.includesSettingsDescriptions)
                        // A switch, as in Figma. Turning it on asks first; it springs back afterwards.
                        SettingsToggleRow("Reset to Default Settings",
                                          isOn: Binding(
                                              get: { isConfirmingReset },
                                              set: { if $0 { Haptics.play(.warning); isConfirmingReset = true } }
                                          ),
                                          hint: "Asks before resetting",
                                          agentNeedsConfirmation: true)
                    }
                    if app.services.accountsAvailable {
                        AgentButton("Sign out", needsConfirmation: true) {
                            Task {
                                do { try await app.services.auth.signOut() }
                                catch { signOutError = "Couldn't sign out. Please try again." }
                            }
                        }
                        .buttonStyle(.pill(.outline))
                    }
                }
            }
            .padding(.horizontal, 24)
            .padding(.top, 16)
            .padding(.bottom, 32)
        }
        .safeAreaInset(edge: .top, spacing: 0) { header }
        .background(Color.black.ignoresSafeArea())
        .environment(\.colorScheme, .dark)
        .toolbar(.hidden, for: .navigationBar)
        // VoiceOver two-finger scrub goes back, since the system back button is hidden.
        .accessibilityAction(.escape) { done() }
        .confirmationDialog(
            "Reset all settings to their defaults?",
            isPresented: $isConfirmingReset,
            titleVisibility: .visible
        ) {
            Button("Reset", role: .destructive) {
                viewModel.resetToDefaults()
                AccessibilityNotification.Announcement("Settings reset to defaults").post()
            }
            Button("Cancel", role: .cancel) {}
        }
        .alert("Account", isPresented: Binding(
            get: { signOutError != nil }, set: { if !$0 { signOutError = nil } }
        )) { Button("OK") { signOutError = nil } } message: {
            Text(signOutError ?? "")
        }
    }

    // MARK: - Header

    private var header: some View {
        HStack(spacing: 8) {
            Button(action: done) {
                Image(systemName: "chevron.left")
                    .font(.largeTitle.bold())
                    .foregroundStyle(Theme.textOffWhite)
                    .frame(width: 40, height: 40)
                    .minimumTapTarget()
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(onDone == nil ? "Back" : "Done")
            .accessibilityHint(onDone == nil ? "Changes are already saved." : "Saves your settings and starts the tutorial.")
            .agentButton(onDone == nil ? "Back" : "Done", hint: "closes settings", needsConfirmation: false, action: done)
            Text("Settings")
                .font(.largeTitle.bold())
                .foregroundStyle(.white)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 4)
        .background(Color.black.ignoresSafeArea(edges: .top))
    }

    // MARK: - Voice assistant

    /// The Claude API key the voice assistant needs. Typed by hand only: never by voice.
    private var voiceAssistantCard: some View {
        @Bindable var viewModel = viewModel
        return VStack(alignment: .leading, spacing: 12) {
            Text(viewModel.hasSavedAPIKey
                ? "A Claude API key is saved. What you say to the assistant is sent to Anthropic to be understood."
                : "Add a Claude API key to control the app by voice. What you say to the assistant is sent to Anthropic to be understood.")
                .font(.callout)
                .foregroundStyle(Theme.textOffWhite)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                SecureField("Claude API key", text: $viewModel.apiKeyDraft)
                    .textContentType(.password)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12)
                    .frame(minHeight: AccessibilityMetrics.minimumTapTarget)
                    .background(.black, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .onSubmit { viewModel.saveAPIKey() }
                Button("Save") { viewModel.saveAPIKey() }
                    .buttonStyle(.pill(.primary, size: .compact))
                    .fixedSize()
                    .disabled(viewModel.apiKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            if viewModel.hasSavedAPIKey {
                Button("Remove Saved Key", role: .destructive) { viewModel.removeAPIKey() }
                    .buttonStyle(.pill(.destructive, size: .compact))
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.darkGrey, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    // MARK: - Lists

    private var autoRepeatChoices: some View {
        VStack(spacing: 0) {
            ForEach(Array(AutoRepeat.allCases.enumerated()), id: \.element) { index, option in
                if index > 0 { SettingsSeparator() }
                SettingsChoiceRow(
                    option.displayName,
                    isSelected: viewModel.autoRepeat == option
                ) {
                    viewModel.autoRepeat = option
                }
            }
        }
        .background(Theme.darkGrey)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .accessibilityElement(children: .contain)
    }

    private func topicToggles(
        _ title: String,
        list: InfoTopicList,
        topics: [InfoTopic],
        description: String?
    ) -> some View {
        SettingsSubsection(title, description: description) {
            SettingsGroup {
                ForEach(topics, id: \.self) { topic in
                    SettingsToggleRow(topic.displayName, isOn: topicBinding(topic, in: list), hint: topic.detail)
                }
            }
        }
    }

    private func topicBinding(_ topic: InfoTopic, in list: InfoTopicList) -> Binding<Bool> {
        Binding(
            get: { viewModel.isSelected(topic, in: list) },
            set: { _ in viewModel.toggle(topic, in: list) }
        )
    }

    private var metricBinding: Binding<Bool> {
        Binding(
            get: { viewModel.profile.distanceUnits.system() == .metric },
            set: { viewModel.profile.distanceUnits = $0 ? .metres : .feet }
        )
    }

    private var usesMetric: Bool { viewModel.profile.distanceUnits.system() == .metric }

    private var obstacleWarningControls: some View {
        VStack(alignment: .leading, spacing: 8) {
            SettingsGroup {
                SettingsSteppedSliderRow(
                    "Warn me about",
                    selection: Binding(
                        get: { DangerLevel.allCases.firstIndex(of: viewModel.minimumDanger) ?? 1 },
                        set: { viewModel.minimumDanger = DangerLevel.allCases[$0] }
                    ),
                    values: DangerLevel.allCases.map(\.displayName),
                    explanation: "Choose the minimum danger level for obstacle warnings.",
                    hapticsEnabled: viewModel.isEnabled(.haptics)
                )
                SettingsSteppedSliderRow(
                    "Warning distance",
                    selection: Binding(
                        get: { AlertFilter.distanceChoices.firstIndex(of: viewModel.warningDistance) ?? 1 },
                        set: { viewModel.warningDistance = AlertFilter.distanceChoices[$0] }
                    ),
                    values: AlertFilter.distanceChoices.map { AlertFilter.distanceLabel($0, usesMetricUnits: usesMetric) },
                    spokenValues: AlertFilter.distanceChoices.map {
                        AlertFilter.distanceLabel($0, usesMetricUnits: usesMetric, spoken: true)
                    },
                    explanation: "Choose how far away obstacle warnings begin. Longer distances give earlier warnings.",
                    hapticsEnabled: viewModel.isEnabled(.haptics)
                )
            }
            Text("Drop-offs always trigger warnings from at least \(AlertFilter.distanceLabel(2.5, usesMetricUnits: usesMetric, spoken: true)) away, regardless of these settings.")
                .font(.callout)
                .foregroundStyle(Theme.textOffWhite.opacity(0.8))
                .padding(.horizontal, 8)
        }
    }

    private func channelBinding(_ channel: GuidanceChannels) -> Binding<Bool> {
        Binding(
            get: { viewModel.isEnabled(channel) },
            set: { viewModel.setChannel(channel, enabled: $0) }
        )
    }

    private static let prioritizedTopics: [InfoTopic] =
        [.detailedDescription, .trafficAndCrowds, .openingsAndObstacles, .signsAndText]

}

// MARK: - Building blocks

/// Toggle "on" color from the Figma switch component.
let settingsToggleTint = Color.blue

/// Section with a 28 pt bold title ("Basics", "Advanced").
struct SettingsSection<Content: View>: View {
    let title: String
    var spacing: CGFloat = 16
    @ViewBuilder let content: Content

    init(_ title: String, spacing: CGFloat = 16, @ViewBuilder content: () -> Content) {
        self.title = title
        self.spacing = spacing
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: spacing) {
            Text(title)
                .font(.title.bold())
                .foregroundStyle(Theme.textOffWhite)
                .accessibilityAddTraits(.isHeader)
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A 20 pt semibold subtitle over a card ("Auto Repeat Announcements").
struct SettingsSubsection<Content: View>: View {
    let title: String
    var description: String?
    @ViewBuilder let content: Content

    init(_ title: String, description: String? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.description = description
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(Theme.textOffWhite)
                    .opacity(0.8)
                    .accessibilityAddTraits(.isHeader)
                if let description {
                    Text(description)
                        .font(.callout)
                        .foregroundStyle(Theme.textOffWhite.opacity(0.8))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.horizontal, 8)
            content
                // The voice agent says "Prompted Announcements, Signs" rather than just "Signs".
                .environment(\.agentLabelPrefix, title)
        }
        .padding(.vertical, 4)
    }
}

/// Dark grey rounded card; rows are separated by thin cyan lines.
struct SettingsGroup<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        VStack(spacing: 0) {
            Group(subviews: content) { rows in
                ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                    if index > 0 { SettingsSeparator() }
                    row
                }
            }
        }
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.darkGrey, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .accessibilityElement(children: .contain)
    }
}

struct SettingsSeparator: View {
    var body: some View {
        Rectangle()
            .fill(Theme.goodButton)
            .frame(height: 1)
            .accessibilityHidden(true)
    }
}

/// A title, optional description, and a switch. `large` is the 22 pt Basics style.
struct SettingsToggleRow: View {
    let title: String
    var description: String?
    var hint: String?
    var large: Bool
    var agentNeedsConfirmation: Bool?
    @Binding var isOn: Bool

    init(_ title: String, description: String? = nil, isOn: Binding<Bool>, hint: String? = nil,
         agentNeedsConfirmation: Bool? = nil, large: Bool = false) {
        self.title = title
        self.agentNeedsConfirmation = agentNeedsConfirmation
        self.description = description
        self.hint = hint
        self.large = large
        _isOn = isOn
    }

    var body: some View {
        Toggle(isOn: $isOn.withSelectionHaptic()) {
            VStack(alignment: .leading, spacing: 0) {
                Text(title)
                    .font(large ? .title2 : .body)
                    .foregroundStyle(large ? .white : Theme.textOffWhite)
                if let description {
                    Text(description)
                        .font(.callout)
                        .foregroundStyle(.white)
                }
            }
        }
        .tint(settingsToggleTint)
        .padding(.horizontal, 8)
        .padding(.vertical, 16)
        .frame(maxWidth: .infinity, minHeight: AccessibilityMetrics.minimumTapTarget, alignment: .leading)
        .accessibilityHint(hint ?? "")
        .agentToggle(title, isOn: $isOn, needsConfirmation: agentNeedsConfirmation)
    }
}

/// One choice in a pick-one list. The selected choice is filled cyan with black text.
struct SettingsChoiceRow: View {
    let title: String
    let isSelected: Bool
    let action: () -> Void

    init(_ title: String, isSelected: Bool, action: @escaping () -> Void) {
        self.title = title
        self.isSelected = isSelected
        self.action = action
    }

    var body: some View {
        Button {
            Haptics.play(.selection)
            action()
        } label: {
            Text(title)
                .font(.body)
                .foregroundStyle(isSelected ? .black : Theme.textOffWhite)
                .padding(.horizontal, 24)
                .padding(.vertical, 12)
                .frame(maxWidth: .infinity, minHeight: AccessibilityMetrics.minimumTapTarget, alignment: .leading)
                .background(isSelected ? Theme.goodButton : .clear)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .agentButton(title, hint: isSelected ? "checked; press to uncheck" : "unchecked; press to check", isSelected: isSelected, action: action)
    }
}

#Preview {
    NavigationStack {
        SettingsView(app: .preview)
    }
}

/// A row in a settings card that opens another page.
private struct SettingsLinkRow<Destination: View>: View {
    let title: String
    let hint: String
    @ViewBuilder let destination: () -> Destination

    init(_ title: String, hint: String, @ViewBuilder destination: @escaping () -> Destination) {
        self.title = title
        self.hint = hint
        self.destination = destination
    }

    var body: some View {
        NavigationLink(destination: destination) {
            HStack {
                Text(title)
                    .font(.body)
                    .foregroundStyle(Theme.textOffWhite)
                Spacer()
                Image(systemName: "chevron.right")
                    .foregroundStyle(Theme.textOffWhite)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 16)
            .frame(maxWidth: .infinity, minHeight: AccessibilityMetrics.minimumTapTarget, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint(hint)
    }
}

/// A slider that snaps to named steps ("Warn me about": Low … Critical), on a settings card.
private struct SettingsSteppedSliderRow: View {
    let title: String
    @Binding var selection: Int
    let values: [String]
    var spokenValues: [String]?
    let explanation: String
    let hapticsEnabled: Bool

    init(
        _ title: String,
        selection: Binding<Int>,
        values: [String],
        spokenValues: [String]? = nil,
        explanation: String,
        hapticsEnabled: Bool
    ) {
        self.title = title
        _selection = selection
        self.values = values
        self.spokenValues = spokenValues
        self.explanation = explanation
        self.hapticsEnabled = hapticsEnabled
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.body)
            Text(values[selection]).font(.subheadline.bold())
            Slider(
                value: Binding(
                    get: { Double(selection) },
                    set: { selection = min(values.count - 1, max(0, Int($0.rounded()))) }
                ),
                in: 0...Double(values.count - 1),
                step: 1
            ) { Text(title) }
            .tint(settingsToggleTint)
            Text(explanation)
                .font(.callout)
                .foregroundStyle(Theme.textOffWhite.opacity(0.8))
        }
        .foregroundStyle(Theme.textOffWhite)
        .padding(.horizontal, 8)
        .padding(.vertical, 16)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue((spokenValues ?? values)[selection])
        .accessibilityHint(explanation)
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: selection = min(selection + 1, values.count - 1)
            case .decrement: selection = max(selection - 1, 0)
            @unknown default: break
            }
        }
        .sensoryFeedback(.selection, trigger: selection) { _, _ in hapticsEnabled }
    }
}
// MARK: - Styling

enum SettingsPalette {
    static let background = Color(red: 0.11, green: 0.16, blue: 0.23)
    static let card = Color(white: 0.29)
    static let done = Color(red: 0.22, green: 0.55, blue: 0.24)
    /// Lighter than system blue so checkmarks keep 3:1 contrast on the gray cards.
    static let accent = Color(red: 0.40, green: 0.66, blue: 1.0)
    static let rowSeparator = Color.white.opacity(0.22)
    static let cardSeparator = Color.white.opacity(0.35)
}

extension View {
    func settingsCardBackground() -> some View {
        background(SettingsPalette.card, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(.white, lineWidth: 1.5)
            )
    }
}

