import SwiftUI
import UIKit

/// Colors from the AccessAble design.
enum Theme {
    /// Figma "v2-good-button-color": primary action fill. Black text on it.
    static let cyan = goodButton
    /// Figma "v2-descructive-color": destructive / urgent fill. White text on it (4.6:1).
    static let red = Color(hex: 0xD53F3D)
    static let navy = Color(red: 0.12, green: 0.16, blue: 0.23)
    /// Bottom control panel behind Call Help / Pause Trip.
    static let panel = Color(white: 0.2)
    static let bubble = Color(white: 0.33)
    static let placeholder = Color(white: 0.94)
    static let online = Color(red: 0.24, green: 0.45, blue: 0.27)
    static let sparkle = Color(red: 0.98, green: 0.92, blue: 0.48)
    /// Opacity for controls that are shown but not active (tutorial, first/last route).
    static let dimmedOpacity = 0.45
    static let textOffWhite = Color(white: 0.94)
    /// Figma "dark-drey": card fill on the Settings page.
    static let darkGrey = Color(hex: 0x383838)
    /// Figma "v2-good-button-color": primary buttons, route tags, separators, selected choices.
    static let goodButton = Color(hex: 0xB1FCF9)
    /// Figma "neutral-light-grey": the From / To labels and empty search fields.
    static let lightGrey = Color(hex: 0xD6D6D6)
    /// Outline of the search fields.
    static let fieldBorder = Color(hex: 0xEEEEEE)
    /// Figma "neutral-dark-grey": the destination label on the trip map.
    static let darkGreyLabel = Color(hex: 0x4F4F4F)
    /// The "you are here" arrow on the trip map.
    static let userArrow = Color(hex: 0x271EC5)
    /// Ring around the Camera button when the trip shows the map.
    static let cameraToggleBorder = Color(hex: 0xC4FDFA)
}

// MARK: - Buttons

/// Full-width rounded button used across the redesigned screens (Figma "Button":
/// Title2/Emphasized, 24 × 12 padding, 16 pt corners). Compact buttons stay capsules.
struct PillButtonStyle: ButtonStyle {
    enum Kind { case primary, destructive, outline }
    enum Size { case regular, compact }

    var kind: Kind
    var size: Size = .regular

    func makeBody(configuration: Configuration) -> some View {
        PillButtonBody(configuration: configuration, kind: kind, size: size)
    }

    private struct PillButtonBody: View {
        let configuration: Configuration
        let kind: Kind
        let size: Size
        @Environment(\.isEnabled) private var isEnabled

        var body: some View {
            configuration.label
                .font(size == .regular ? .title2.bold() : .title3)
                .multilineTextAlignment(.center)
                .foregroundStyle(foreground)
                .padding(.horizontal, size == .regular ? 24 : 18)
                .padding(.vertical, size == .regular ? 12 : 8)
                .frame(maxWidth: size == .regular ? .infinity : nil)
                .frame(minHeight: size == .regular ? 52 : AccessibilityMetrics.minimumTapTarget)
                .background(background, in: shape)
                .overlay {
                    if kind == .outline {
                        shape.strokeBorder(Theme.goodButton, lineWidth: 2)
                    }
                }
                .contentShape(shape)
                .opacity(isEnabled ? (configuration.isPressed ? 0.75 : 1) : 0.5)
        }

        /// 16 pt corners; compact buttons use a radius past half their height, which SwiftUI
        /// clamps to a capsule.
        private var shape: RoundedRectangle {
            RoundedRectangle(cornerRadius: size == .regular ? 16 : 100, style: .continuous)
        }

        private var foreground: Color {
            switch kind {
            case .primary: .black
            case .destructive: Theme.textOffWhite
            case .outline: Theme.goodButton
            }
        }

        private var background: Color {
            switch kind {
            case .primary: Theme.cyan
            case .destructive: Theme.red
            case .outline: .black.opacity(0.001)
            }
        }
    }
}

extension ButtonStyle where Self == PillButtonStyle {
    static func pill(_ kind: PillButtonStyle.Kind, size: PillButtonStyle.Size = .regular) -> PillButtonStyle {
        PillButtonStyle(kind: kind, size: size)
    }
}

/// Round icon button (settings, voice commands, map / camera, call, message).
/// Figma "Infomation button": 66 pt circle, 34 pt symbol. The voice agent can press it by its
/// label unless `isAgentControl` is false.
struct CircleIconButton: View {
    let systemImage: String
    let label: String
    var hint: LocalizedStringKey?
    var fill: Color = Theme.cyan
    var foreground: Color = .black
    var border: Color?
    var diameter: CGFloat = 66
    /// Ask before the voice agent presses it. Nil inherits `agentActionsNeedConfirmation`.
    var agentNeedsConfirmation: Bool?
    var isAgentControl = true
    let action: () -> Void

    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.agentControlsHidden) private var agentControlsHidden

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: diameter * 0.515))
                .foregroundStyle(foreground)
                .frame(width: diameter, height: diameter)
                .background(fill, in: Circle())
                .overlay {
                    if let border { Circle().strokeBorder(border, lineWidth: 3) }
                }
                .opacity(isEnabled ? 1 : Theme.dimmedOpacity)
                .frame(minWidth: AccessibilityMetrics.minimumTapTarget, minHeight: AccessibilityMetrics.minimumTapTarget)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityHint(hint ?? "")
        .agentButton(label, needsConfirmation: agentNeedsConfirmation, action: action)
        .environment(\.agentControlsHidden, agentControlsHidden || !isAgentControl)
    }
}

/// The AccessAble mark from Figma: an eye with a glowing sparkle in a dark circle.
/// The `AppLogo` image set is rendered from the Figma SVG (its glow uses SVG filters,
/// which asset-catalog vectors can't draw).
struct AppLogo: View {
    var size: CGFloat = 155

    var body: some View {
        Image("AppLogo")
            .resizable()
            .scaledToFit()
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

/// Red round microphone button (Figma "Mute"): 38 pt symbol area, 4 pt padding, 3 pt ring.
struct MicButton: View {
    var isMuted: Bool
    var hint: LocalizedStringKey = "Lets the AI agent hear your commands and questions"
    let action: () -> Void

    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: action) {
            // Red while muted, cyan while listening, so the state shows at a glance.
            Image(systemName: isMuted ? "mic.slash" : "mic.fill")
                .font(.system(size: 26))
                .foregroundStyle(isMuted ? Theme.textOffWhite : .black)
                .frame(width: 38, height: 38)
                // 52 pt across, as tall as Search Destination
                .padding(7)
                .background(isMuted ? Theme.red : Theme.cyan, in: Circle())
                .overlay(Circle().strokeBorder(isMuted ? Theme.red : Theme.cyan, lineWidth: 3))
                .padding(3)
                .opacity(isEnabled ? 1 : Theme.dimmedOpacity)
                .frame(minWidth: AccessibilityMetrics.minimumTapTarget, minHeight: AccessibilityMetrics.minimumTapTarget)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(isMuted ? "Unmute microphone" : "Mute microphone")
        .accessibilityHint(hint)
    }
}

/// Outlined label for a route's facts ("16 min walk", "More Stairs", "Recorded Route").
struct RouteTag: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.title3)
            .foregroundStyle(Theme.goodButton)
            .padding(.horizontal, 14)
            .padding(.vertical, 2)
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(Theme.goodButton, lineWidth: 2)
            )
    }
}

/// Place name in Title1 with its address underneath, at the top of the route cards.
struct PlaceTitle: View {
    let place: SamplePlace

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(place.name)
                .font(.title.bold())
                .accessibilityAddTraits(.isHeader)
            if !place.address.isEmpty {
                Text(place.address)
                    .font(.body)
            }
        }
        .foregroundStyle(Theme.textOffWhite)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Collapsible "Steps" box on the route cards (Figma "collapsable drop down"). Collapsed it is one row with a
/// chevron; opened, it shows the numbered steps, as on place details.
struct StepsDisclosure: View {
    let steps: [String]
    @Binding var isExpanded: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button(action: toggle) {
                HStack(spacing: 10) {
                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                        .font(.title2)
                        .frame(width: 22)
                        .accessibilityHidden(true)
                    Text("Steps")
                        .font(.title2.bold())
                    Spacer(minLength: 0)
                }
                .frame(minHeight: AccessibilityMetrics.minimumTapTarget - 8)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Steps, \(steps.count) of them")
            .accessibilityValue(isExpanded ? "Expanded" : "Collapsed")
            .accessibilityHint(isExpanded ? "Hides the steps" : "Shows the steps")
            .agentButton(isExpanded ? "Hide steps" : "Show steps", action: toggle)

            if isExpanded {
                NumberedRouteSteps(steps: steps, showsAll: true)
                    .padding(.bottom, 8)
                    .transition(.opacity)
            }
        }
        .foregroundStyle(Theme.textOffWhite)
        .padding(.horizontal, 16)
        .padding(.vertical, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.darkGrey, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func toggle() {
        Haptics.play(.selection)
        withAnimation(.easeInOut(duration: 0.2)) { isExpanded.toggle() }
    }
}

struct CameraBackdrop: View {
    var body: some View {
        LinearGradient(
            colors: [
                Color(red: 0.10, green: 0.13, blue: 0.20),
                Color(red: 0.16, green: 0.19, blue: 0.25),
                Color(red: 0.34, green: 0.25, blue: 0.13),
            ],
            startPoint: .top,
            endPoint: .bottom
        )
        .ignoresSafeArea()
        .accessibilityHidden(true)
    }
}

/// Large title with a back chevron, as on Search Destination and Call Help.
struct ScreenHeader: View {
    let title: LocalizedStringKey
    let onBack: () -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        HStack(spacing: 8) {
            Button(action: onBack) {
                Image(systemName: "chevron.left")
                    .font(.largeTitle.bold())
                    .foregroundStyle(Theme.textOffWhite)
                    .minimumTapTarget()
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Back")
            .agentButton("Back", action: onBack)

            // One line like the design; wrap instead at accessibility text sizes.
            Text(title)
                .font(.largeTitle.bold())
                .foregroundStyle(.white)
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                .minimumScaleFactor(dynamicTypeSize.isAccessibilitySize ? 1 : 0.75)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
        }
    }
}

/// Black card with 40 pt top corners that sits on the bottom edge (Figma "choice").
struct BottomCard<Content: View>: View {
    var spacing: CGFloat = 16
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: spacing) {
            content
        }
        .padding(24)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            UnevenRoundedRectangle(topLeadingRadius: 40, topTrailingRadius: 40, style: .continuous)
                .fill(.black)
                .ignoresSafeArea(edges: .bottom)
        )
    }
}

extension View {
    /// Fills the bottom safe area with black under a scrolling `BottomCard`. A ScrollView clips its
    /// content's background at the safe area, which would leave a strip of the backdrop there; a
    /// zero-height inset outside the scroll view is not clipped, and the buttons stay in the scroll
    /// content so they remain reachable in landscape and at large text sizes.
    func blackToBottomEdge() -> some View {
        safeAreaInset(edge: .bottom, spacing: 0) {
            Color.clear
                .frame(height: 0)
                .background(Color.black.ignoresSafeArea(edges: .bottom))
        }
    }
}

/// Rounded square with a photo of the place (from `PlacePhotoService`), light gray until one
/// loads or when there is none. The overlay given (an icon) only shows while there's no photo.
struct PlaceThumbnail<Overlay: View>: View {
    var name: String?
    var coordinate: GeoCoordinate?
    var size: CGFloat = 80
    @ViewBuilder var overlay: Overlay

    @State private var photo: PlacePhoto?

    var body: some View {
        RoundedRectangle(cornerRadius: 16, style: .continuous)
            .fill(Theme.placeholder)
            .frame(width: size, height: size)
            .overlay {
                if let photo {
                    Image(uiImage: photo.image)
                        .resizable()
                        .scaledToFill()
                        .frame(width: size, height: size)
                        .transition(.opacity)
                } else {
                    overlay
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .accessibilityHidden(true)
            .task(id: lookupKey) {
                guard let name, let coordinate else { return }
                let found = await PlacePhotoService.shared.photo(name: name, coordinate: coordinate)
                withAnimation(.easeOut(duration: 0.2)) { photo = found }
            }
    }

    private var lookupKey: String {
        guard let name, let coordinate else { return "" }
        return "\(name)|\(coordinate.latitude),\(coordinate.longitude)"
    }
}

extension PlaceThumbnail where Overlay == EmptyView {
    init(name: String? = nil, coordinate: GeoCoordinate? = nil, size: CGFloat = 80) {
        self.init(name: name, coordinate: coordinate, size: size) { EmptyView() }
    }
}

/// The large photo at the top of a place's details, with where it came from. Nothing while
/// loading or when no photo is found, so the card doesn't jump around for a gray box.
struct PlaceHeaderPhoto: View {
    let name: String
    let coordinate: GeoCoordinate

    @State private var photo: PlacePhoto?

    var body: some View {
        Group {
            if let photo {
                VStack(alignment: .leading, spacing: 4) {
                    Color.clear
                        .frame(maxWidth: .infinity)
                        .frame(height: 180)
                        .overlay {
                            Image(uiImage: photo.image)
                                .resizable()
                                .scaledToFill()
                        }
                        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                        .accessibilityLabel("Photo of \(name)")
                        .accessibilityAddTraits(.isImage)
                    Text("Photo: \(photo.credit)")
                        .font(.caption2)
                        .foregroundStyle(.white.opacity(0.6))
                        .accessibilityHidden(true)
                }
                .transition(.opacity)
            }
        }
        .task(id: "\(name)|\(coordinate.latitude),\(coordinate.longitude)") {
            let found = await PlacePhotoService.shared.photo(name: name, coordinate: coordinate)
            withAnimation(.easeOut(duration: 0.25)) { photo = found }
        }
    }
}

/// "4.5 ★★★★☆ (45)"
struct RatingView: View {
    let rating: Double
    let reviewCount: Int

    var body: some View {
        HStack(spacing: 8) {
            Text(rating, format: .number.precision(.fractionLength(1)))
            HStack(spacing: 4) {
                ForEach(0..<5, id: \.self) { index in
                    Image(systemName: symbol(for: index))
                }
            }
            Text(verbatim: "(\(reviewCount))")
        }
        .font(.body)
        .foregroundStyle(Theme.textOffWhite)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Rated \(rating.formatted(.number.precision(.fractionLength(1)))) out of 5, \(reviewCount) reviews")
    }

    private func symbol(for index: Int) -> String {
        let value = rating - Double(index)
        if value >= 1 { return "star.fill" }
        if value >= 0.5 { return "star.leadinghalf.filled" }
        return "star"
    }
}

/// Gray circle avatar with a green dot when the person is available.
struct HelperAvatar: View {
    var isOnline: Bool
    var size: CGFloat = 60

    var body: some View {
        Circle()
            .fill(Theme.placeholder)
            .frame(width: size, height: size)
            .overlay(alignment: .bottomTrailing) {
                if isOnline {
                    Circle()
                        .fill(Theme.online)
                        .frame(width: size * 0.27, height: size * 0.27)
                }
            }
            .accessibilityHidden(true)
    }
}

/// Wraps children onto new lines, like the category chips on Search Destination.
struct FlowLayout: Layout {
    var spacing: CGFloat = 10

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(proposal: proposal, subviews: subviews)
        let height = rows.last.map { $0.y + $0.height } ?? 0
        return CGSize(width: proposal.width ?? rows.map(\.width).max() ?? 0, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for row in arrange(proposal: ProposedViewSize(width: bounds.width, height: nil), subviews: subviews) {
            var x = bounds.minX
            for index in row.indices {
                let size = subviews[index].sizeThatFits(.unspecified)
                subviews[index].place(at: CGPoint(x: x, y: bounds.minY + row.y), proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
        }
    }

    private struct Row {
        var indices: [Int] = []
        var y: CGFloat = 0
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    private func arrange(proposal: ProposedViewSize, subviews: Subviews) -> [Row] {
        let maxWidth = proposal.width ?? .infinity
        var rows: [Row] = [Row()]
        for index in subviews.indices {
            let size = subviews[index].sizeThatFits(.unspecified)
            var row = rows[rows.count - 1]
            let neededWidth = row.indices.isEmpty ? size.width : row.width + spacing + size.width
            if neededWidth > maxWidth, !row.indices.isEmpty {
                let nextY = row.y + row.height + spacing
                rows.append(Row(indices: [index], y: nextY, width: size.width, height: size.height))
            } else {
                row.indices.append(index)
                row.width = neededWidth
                row.height = max(row.height, size.height)
                rows[rows.count - 1] = row
            }
        }
        return rows
    }
}

/// Two-finger swipe, used to switch between the camera and map views.
/// VoiceOver takes multi-finger swipes for itself, so screens also offer an accessibility action.
struct TwoFingerSwipe: UIGestureRecognizerRepresentable {
    var direction: UISwipeGestureRecognizer.Direction = .right
    let action: () -> Void

    func makeUIGestureRecognizer(context: Context) -> UISwipeGestureRecognizer {
        let recognizer = UISwipeGestureRecognizer()
        recognizer.numberOfTouchesRequired = 2
        recognizer.direction = direction
        recognizer.cancelsTouchesInView = false
        return recognizer
    }

    func handleUIGestureRecognizerAction(_ recognizer: UISwipeGestureRecognizer, context: Context) {
        if recognizer.state == .ended { action() }
    }
}

/// Names of the backdrop images in Assets.xcassets. Add an image set with
/// one of these names and it appears; nothing else to change.
enum BackdropAsset {
    static let map = "backdrop_map"          // landing page + tutorial steps 1-5
    static let picture = "backdrop_picture"  // tutorial steps 6-10 (picture mode)
}

/// Shows the named image full-screen if it exists, otherwise nothing,
/// so put your own fallback behind it.
struct BackdropImage: View {
    let name: String

    var body: some View {
        if UIImage(named: name) != nil {
            Color.clear
                .overlay { Image(name).resizable().scaledToFill() }
                .clipped()
                .ignoresSafeArea()
                .accessibilityHidden(true)
        }
    }
}

extension Color {
    init(hex: UInt32) {
        self.init(red: Double((hex >> 16) & 0xFF) / 255,
                  green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255)
    }
}

/// Bulleted route steps, as inside the Steps box.
struct RouteStepsList: View {
    let steps: [SampleRouteStep]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(steps, id: \.self) { step in
                bullet(step.text)
                ForEach(step.details, id: \.self) { detail in
                    bullet(detail).padding(.leading, 16)
                }
            }
        }
        .font(.body)
        .foregroundStyle(Theme.textOffWhite)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Route steps")
    }

    private func bullet(_ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(verbatim: "•").accessibilityHidden(true)
            Text(text)
        }
        .padding(.leading, 8)
    }
}
