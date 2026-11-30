import SwiftUI

/// Owner: User Interaction (3.3 / 3.4). The Settings page, as in the high-fi Figma "settings!" frame.
struct SettingsView: View {
    @State private var viewModel: SettingsViewModel
    @State private var isConfirmingReset = false
    @Environment(\.dismiss) private var dismiss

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
                        SettingsToggleRow("Use Metric for Distance",
                                          description: described("American unit will be used if not selected."),
                                          isOn: $viewModel.preferences.usesMetricUnits, large: true)
                        SettingsToggleRow("Use Time for Distance",
                                          description: described("Estimates the time it takes to walk a certain distance when giving directions."),
                                          isOn: $viewModel.preferences.usesTimeForDistance, large: true)
                    }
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
                    isSelected: viewModel.preferences.autoRepeat == option
                ) {
                    viewModel.preferences.autoRepeat = option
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
private let settingsToggleTint = Color.blue

/// Section with a 28 pt bold title ("Basics", "Advanced").
private struct SettingsSection<Content: View>: View {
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
private struct SettingsSubsection<Content: View>: View {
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
private struct SettingsGroup<Content: View>: View {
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

private struct SettingsSeparator: View {
    var body: some View {
        Rectangle()
            .fill(Theme.goodButton)
            .frame(height: 1)
            .accessibilityHidden(true)
    }
}

/// A title, optional description, and a switch. `large` is the 22 pt Basics style.
private struct SettingsToggleRow: View {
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
private struct SettingsChoiceRow: View {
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
