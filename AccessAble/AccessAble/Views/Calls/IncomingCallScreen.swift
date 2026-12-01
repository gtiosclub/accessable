import SwiftUI

/// A FaceTime-style incoming call: the screen behind blurs and darkens, the caller's picture
/// grows in with rings pulsing out from it, and the big Decline and Accept buttons rise from the
/// bottom. Used both when a caller rings a volunteer and when a volunteer calls back.
///
/// With Reduce Motion on, everything fades in and nothing pulses.
struct IncomingCallScreen: View {
    let name: String
    /// Under the name: "AccessAble video call".
    var subtitle = "AccessAble video call"
    /// Whose picture to show; nil shows the blank avatar.
    var avatarUserID: String?
    var accessibilityLabel: String
    var accessibilityHint = "Answer within 30 seconds."
    var acceptHint = "Answers the call"
    var declineHint = "Declines this call"
    let accept: () -> Void
    let decline: () -> Void
    var acceptFocus: AccessibilityFocusState<Bool>.Binding

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var appeared = false
    @State private var pulsing = false

    private static let avatarSize: CGFloat = 132
    private static let acceptGreen = Color(red: 0.20, green: 0.78, blue: 0.35)

    var body: some View {
        ZStack {
            backdrop
            VStack(spacing: 0) {
                Spacer(minLength: 40)
                caller
                Spacer(minLength: 40)
                buttons
                    .padding(.bottom, 48)
            }
            .padding(.horizontal, 32)
        }
        .foregroundStyle(.white)
        .onAppear {
            withAnimation(reduceMotion ? .easeOut(duration: 0.25) : .spring(response: 0.55, dampingFraction: 0.78)) {
                appeared = true
            }
            // Each ring repeats on its own animation, offset so they ripple one after the other.
            if !reduceMotion { pulsing = true }
        }
    }

    /// The screen behind, blurred and darkened, with a soft glow from the top.
    private var backdrop: some View {
        ZStack {
            Rectangle().fill(.ultraThinMaterial)
            LinearGradient(colors: [Theme.navy.opacity(0.85), .black.opacity(0.92)],
                           startPoint: .top, endPoint: .bottom)
        }
        .ignoresSafeArea()
        .opacity(appeared ? 1 : 0)
        .accessibilityHidden(true)
    }

    private var caller: some View {
        VStack(spacing: 20) {
            ZStack {
                if !reduceMotion {
                    ForEach(0..<2) { ring in
                        Circle()
                            .stroke(.white.opacity(0.35), lineWidth: 2)
                            .frame(width: Self.avatarSize, height: Self.avatarSize)
                            .scaleEffect(pulsing ? 1.7 : 1)
                            .opacity(pulsing ? 0 : 0.9)
                            .animation(.easeOut(duration: 1.8).repeatForever(autoreverses: false)
                                .delay(0.4 + Double(ring) * 0.9), value: pulsing)
                    }
                }
                PersonAvatar(userID: avatarUserID, size: Self.avatarSize)
                    .shadow(color: .black.opacity(0.4), radius: 16, y: 6)
            }
            .scaleEffect(appeared || reduceMotion ? 1 : 0.6)
            .opacity(appeared ? 1 : 0)

            VStack(spacing: 6) {
                Text(name)
                    .font(.largeTitle.weight(.semibold))
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .minimumScaleFactor(0.6)
                Text(subtitle)
                    .font(.title3)
                    .foregroundStyle(.white.opacity(0.75))
            }
            .offset(y: appeared || reduceMotion ? 0 : 24)
            .opacity(appeared ? 1 : 0)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityHint(accessibilityHint)
        .accessibilityAddTraits(.isHeader)
    }

    private var buttons: some View {
        HStack {
            callButton(systemImage: "phone.down.fill", title: "Decline", color: Theme.red,
                       hint: declineHint, action: decline)
            Spacer(minLength: 24)
            callButton(systemImage: "phone.fill", title: "Accept", color: Self.acceptGreen,
                       hint: acceptHint, action: accept)
                .accessibilityFocused(acceptFocus)
        }
        .padding(.horizontal, 12)
        .offset(y: appeared || reduceMotion ? 0 : 160)
        .opacity(appeared ? 1 : 0)
    }

    private func callButton(systemImage: String, title: String, color: Color, hint: String,
                            action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 10) {
                Image(systemName: systemImage)
                    .font(.system(size: 30, weight: .semibold))
                    .frame(width: 76, height: 76)
                    .background(color, in: Circle())
                Text(title).font(.headline)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityHint(hint)
        .accessibilityAddTraits(.isButton)
    }
}

#Preview("Incoming call") {
    @Previewable @AccessibilityFocusState var focused: Bool
    ZStack {
        Color.gray.ignoresSafeArea()
        IncomingCallScreen(name: "Alex", accessibilityLabel: "Incoming call from Alex",
                           accept: {}, decline: {}, acceptFocus: $focused)
    }
}
