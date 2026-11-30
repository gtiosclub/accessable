import SwiftUI

/// Signed-in profile setup: account role → details → guidance → VoiceOver → account → settings → tutorial.
struct OnboardingView: View {
    @Environment(AppViewModel.self) private var app
    @State private var viewModel: OnboardingViewModel
    let onSave: ((UserRole, String, [String]) async throws -> Void)?
    let onSignOut: (() async throws -> Void)?
    @State private var isSaving = false
    @State private var errorMessage: String?

    init(includesAccount: Bool = true,
         onSave: ((UserRole, String, [String]) async throws -> Void)? = nil,
         onSignOut: (() async throws -> Void)? = nil) {
        _viewModel = State(initialValue: OnboardingViewModel(includesAccount: includesAccount))
        self.onSave = onSave
        self.onSignOut = onSignOut
    }

    var body: some View {
        Group {
            switch viewModel.step {
            case .accountRole:
                // Figma "Are you a" screen.
                ScrollView {
                    VStack(spacing: 32) {
                        WelcomeTitle()
                        AppLogo(size: 155)
                        VStack(spacing: 24) {
                            Text("Are you a")
                                .font(.title3.bold())
                                .foregroundStyle(.white)
                            Button("Sighted Volunteer") { viewModel.chooseAccountRole(.volunteer) }
                                .buttonStyle(.pill(.primary))
                                .accessibilityHint("Offer to help blind and low vision callers")
                            Button("Blind/Low Vision User") { viewModel.chooseAccountRole(.caller) }
                                .buttonStyle(.pill(.primary))
                                .accessibilityHint("Get help from sighted volunteers")
                            if let onSignOut {
                                Button("Sign out") {
                                    Task {
                                        do { try await onSignOut() }
                                        catch { errorMessage = "Couldn't sign out. Please try again." }
                                    }
                                }
                                .buttonStyle(.pill(.outline))
                            }
                        }
                    }
                    .padding(.horizontal, 24)
                    .padding(.vertical, 48)
                    .frame(maxWidth: .infinity)
                }
                .scrollBounceBehavior(.basedOnSize)
                .defaultScrollAnchor(.center)
                .background(Color.black.ignoresSafeArea())
            case .accountDetails:
                accountDetails
            case .role:
                RoleQuestionView { viewModel.chooseRole($0) }
            case .voiceOver:
                VoiceOverQuestionView { answer in
                    viewModel.answerVoiceOver(answer)
                    app.profile = viewModel.profile
                    app.preferences.usesSystemScreenReader = answer
                }
            case .account:
                AccountCreationView(
                    error: viewModel.accountError,
                    isLoading: viewModel.isCreatingAccount
                ) { username, password in
                    Task { await viewModel.createAccount(username: username, password: password) }
                }
            case .settings:
                NavigationStack {
                    SettingsView(app: app) { viewModel.finishSettings() }
                }
            case .tutorial:
                TutorialView { viewModel.finishTutorial() }
            case .complete:
                OnboardingCompleteView(
                    onContinue: finish,
                    onRepeatTutorial: { viewModel.repeatTutorial() }
                )
            }
        }
        .disabled(isSaving)
        .overlay { if isSaving { ProgressView("Saving your profile").padding().background(.regularMaterial) } }
        .alert("Account setup", isPresented: Binding(
            get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } }
        )) { Button("OK") { errorMessage = nil } } message: { Text(errorMessage ?? "") }
        .animation(.easeInOut(duration: 0.25), value: viewModel.step)
    }

    private var accountDetails: some View {
        @Bindable var model = viewModel
        return NavigationStack {
            Form {
                Text("Account role: \(model.accountRole.title)")
                TextField("Display name", text: $model.displayName).textContentType(.name)
                TextField("Languages, separated by commas", text: $model.languageText)
                    .accessibilityHint("For example, English, Korean")
                Button("Continue") {
                    if model.accountRole == .volunteer { finish() } else { model.finishAccountDetails() }
                }
                    .disabled(!model.canContinueDetails).frame(minHeight: 44)
                if !model.canContinueDetails {
                    Text("Enter your name and at least one language to continue.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Button("Change account role") { model.returnToAccountRole() }
                    .frame(minHeight: 44)
            }.navigationTitle("Your profile")
        }
    }

    private func finish() {
        guard !isSaving else { return }
        isSaving = true
        Task {
            defer { isSaving = false }
            do {
                if let onSave {
                    try await onSave(viewModel.accountRole,
                        viewModel.displayName.trimmingCharacters(in: .whitespacesAndNewlines),
                        viewModel.languages)
                }
                if viewModel.accountRole == .caller {
                    // usesSystemScreenReader follows the live system, not this self-report (T51).
                    app.completeOnboarding(with: viewModel.profile)
                }
            } catch {
                errorMessage = (error as? UserProfileError)?.localizedDescription
                    ?? "Couldn't save your profile. Check your connection and try again."
            }
        }
    }
}

/// "Welcome to AccessAble" title block shared by the first questions.
private struct WelcomeTitle: View {
    /// Figma "Logo Size": 50 pt, scaled with Dynamic Type like Large Title.
    @ScaledMetric(relativeTo: .largeTitle) private var wordmarkSize: CGFloat = 50

    var body: some View {
        VStack(spacing: 32) {
            Text("Welcome to")
                .font(.title.bold())
            Text("AccessAble")
                .font(.system(size: wordmarkSize, weight: .bold))
                .minimumScaleFactor(0.6)
                .lineLimit(1)
        }
        .foregroundStyle(.white)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

struct RoleQuestionView: View {
    let onChoose: (VisionLevel) -> Void

    var body: some View {
        ScrollView {
            VStack(spacing: 32) {
                WelcomeTitle()
                AppLogo(size: 180)
                Text("Choose your guidance preferences")
                    .font(.title3.bold())
                    .foregroundStyle(.white)
                VStack(spacing: 20) {
                    Button("Sighted / standard guidance") { choose(.sighted) }
                        .buttonStyle(.pill(.primary))
                        .accessibilityLabel("Sighted guidance preferences")
                    Button("Blind / low vision guidance") { choose(.blind) }
                        .buttonStyle(.pill(.primary))
                        .accessibilityLabel("I am blind or have low vision")
                }
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 48)
            .frame(maxWidth: .infinity)
        }
        .scrollBounceBehavior(.basedOnSize)
        .defaultScrollAnchor(.center)
        .background(Color.black.ignoresSafeArea())
    }

    private func choose(_ level: VisionLevel) {
        Haptics.play(.selection)
        onChoose(level)
    }
}

struct VoiceOverQuestionView: View {
    let onAnswer: (Bool) -> Void

    var body: some View {
        ScrollView {
            VStack(spacing: 28) {
                WelcomeTitle()
                Text("Do you use VoiceOver?")
                    .font(.title3.bold())
                    .foregroundStyle(.white)
                VStack(spacing: 20) {
                    Button("Yes") { answer(true) }
                        .buttonStyle(.pill(.primary))
                        .accessibilityLabel("Yes, I use VoiceOver")
                    Button("No") { answer(false) }
                        .buttonStyle(.pill(.destructive))
                        .accessibilityLabel("No, I don't use VoiceOver")
                }
            }
            .padding(.horizontal, 32)
            .padding(.vertical, 48)
            .frame(maxWidth: .infinity)
        }
        .scrollBounceBehavior(.basedOnSize)
        .defaultScrollAnchor(.center)
        .background(Color.black.ignoresSafeArea())
    }

    private func answer(_ usesVoiceOver: Bool) {
        Haptics.play(.selection)
        onAnswer(usesVoiceOver)
    }
}

/// Look and wording of the account screen. Edit values here to match Figma.
struct AccountFormStyle {
    var title = "Create an account"
    var usernameLabel = "Username"
    var usernamePlaceholder = "Create username"
    var passwordLabel = "Password"
    var passwordPlaceholder = "At least 6 characters"
    var buttonTitle = "Create Account"
    var fieldColor = Color(white: 0.22)
    var fieldCornerRadius: CGFloat = 16
    var fieldHeight: CGFloat = 49
    var fieldHorizontalPadding: CGFloat = 16
    var spacing: CGFloat = 16

    static let standard = AccountFormStyle()
}

struct AccountCreationView: View {
    let error: String?
    let isLoading: Bool
    var style: AccountFormStyle = .standard
    let onCreate: (String, String) -> Void

    @State private var username = ""
    @State private var password = ""

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: style.spacing) {
                WelcomeTitle()
                    .frame(maxWidth: .infinity)
                    .padding(.bottom, 12)

                Text(style.title)
                    .font(.title3.bold())
                    .accessibilityAddTraits(.isHeader)

                field(style.usernameLabel) {
                    TextField(style.usernamePlaceholder, text: $username)
                        .font(.title3)
                        .textContentType(.username)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }
                field(style.passwordLabel) {
                    SecureField(style.passwordPlaceholder, text: $password)
                        .font(.title3)
                }

                if let error {
                    Text(error)
                        .font(.subheadline)
                        .foregroundStyle(Theme.red)
                        .accessibilityLabel("Error: \(error)")
                }

                Button(style.buttonTitle) { onCreate(username, password) }
                    .buttonStyle(.pill(.primary))
                    .disabled(isLoading)
                    .overlay { if isLoading { ProgressView().tint(.black) } }
                    .padding(.top, 8)
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 32)
            .padding(.vertical, 48)
            .frame(maxWidth: .infinity)
        }
        .scrollBounceBehavior(.basedOnSize)
        .defaultScrollAnchor(.center)
        .background(Color.black.ignoresSafeArea())
        .onChange(of: error) { _, message in
            if let message { AccessibilityNotification.Announcement(message).post() }
        }
    }

    private func field<Field: View>(_ label: String, @ViewBuilder content: () -> Field) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label).font(.subheadline.weight(.semibold))
            content()
                .padding(.horizontal, style.fieldHorizontalPadding)
                .frame(minHeight: style.fieldHeight)
                .background(style.fieldColor, in: RoundedRectangle(cornerRadius: style.fieldCornerRadius, style: .continuous))
        }
    }
}

struct OnboardingCompleteView: View {
    let onContinue: () -> Void
    let onRepeatTutorial: () -> Void

    private let accent = Color(red: 0.76, green: 0.97, blue: 0.96) // light cyan

    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                AppLogo(size: 170)
                    .padding(.bottom, 16)

                Text("Onboarding Successful")
                    .font(.title2.bold())
                    .accessibilityAddTraits(.isHeader)

                Text("You're all set and ready to get started with your experience")
                    .font(.body)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 260)

                VStack(spacing: 24) {
                    Button("Continue", action: onContinue)
                        .buttonStyle(OnboardingButtonStyle(
                            fill: accent,
                            foreground: .black,
                            border: nil
                        ))
                    Button("Repeat Tutorial", action: onRepeatTutorial)
                        .buttonStyle(OnboardingButtonStyle(
                            fill: .black,
                            foreground: accent,
                            border: accent
                        ))
                }
                .padding(.top, 38)
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 28)
            .padding(.vertical, 48)
            .frame(maxWidth: .infinity)
        }
        .scrollBounceBehavior(.basedOnSize)
        .defaultScrollAnchor(.center)
        .background(Color.black.ignoresSafeArea())
    }
}

private struct OnboardingButtonStyle: ButtonStyle {
    let fill: Color
    let foreground: Color
    let border: Color?

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.title3.bold())
            .foregroundStyle(foreground)
            .frame(maxWidth: .infinity)
            .frame(height: 58)
            .background(fill, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
            .overlay {
                if let border {
                    RoundedRectangle(cornerRadius: 24, style: .continuous)
                        .strokeBorder(border, lineWidth: 2)
                }
            }
            .opacity(configuration.isPressed ? 0.7 : 1)
    }
}

#Preview("Onboarding") {
    OnboardingView()
        .environment(AppViewModel(defaults: UserDefaults(suiteName: "preview-onboarding") ?? .standard, services: .preview))
        .preferredColorScheme(.dark)
}

#Preview("Account") {
    AccountCreationView(error: nil, isLoading: false) { _, _ in }
        .preferredColorScheme(.dark)
}

#Preview("Complete") {
    OnboardingCompleteView(onContinue: {}, onRepeatTutorial: {})
}
