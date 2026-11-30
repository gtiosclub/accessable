import SwiftUI

/// "Welcome back to AccessAble": shown briefly over the landing page when the app opens
/// for someone who has already finished onboarding. Tapping skips it.
struct WelcomeBackView: View {
    var body: some View {
        VStack(spacing: 32) {
            Text("Welcome back to")
                .font(.title2.bold())
            AppLogo(size: 155)
            Text("AccessAble")
                .font(.largeTitle.bold())
        }
        .foregroundStyle(.white)
        .multilineTextAlignment(.center)
        .padding(.horizontal, 24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.black.ignoresSafeArea())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Welcome back to AccessAble")
        .accessibilityAddTraits(.isHeader)
    }
}

#Preview {
    WelcomeBackView()
}
