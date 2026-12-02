import SwiftUI

/// Signed-in profile setup: account role → settings → tutorial, or just the role for a volunteer.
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
                            Button("Sighted Volunteer") {
                                viewModel.chooseAccountRole(.volunteer)
                                finish()
                            }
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

    private func finish() {
        guard !isSaving else { return }
        isSaving = true
        Task {
            defer { isSaving = false }
            do {
                if let onSave {
                    try await onSave(viewModel.accountRole,
                        viewModel.defaultDisplayName, OnboardingViewModel.defaultLanguages)
                }
                if viewModel.accountRole == .caller {
                    // usesSystemScreenReader follows the live system, not this self-report (T51).
                    // The profile as it stands, so what was chosen on the settings page is kept.
                    app.completeOnboarding(with: app.profile)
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

#Preview("Complete") {
    OnboardingCompleteView(onContinue: {}, onRepeatTutorial: {})
}
