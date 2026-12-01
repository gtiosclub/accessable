import SwiftUI

/// What the trip screen's direction banner shows; see `TripSessionViewModel.directionBanner`.
struct DirectionBannerContent: Equatable {
    var symbolName: String?
    /// "150 ft"; nil while paused, off route, or with a status line instead of a maneuver.
    var distance: String?
    var instruction: String
    /// The maneuver after this one, for the "Then" tab under the banner.
    var thenSymbolName: String?
    /// The banner reads as one element: the distance, the instruction and the maneuver after it.
    var accessibilityLabel: String
}

/// The next maneuver across the top of the trip screen: its arrow, how far off it is and the instruction, a control at
/// the trailing edge, and the maneuver after it in a "Then" tab underneath. Styled like the rest of the trip screen:
/// a black panel like the control panel, cyan for directions, and the app's system text styles.
struct DirectionBanner<Accessory: View>: View {
    let content: DirectionBannerContent
    @ViewBuilder let accessory: () -> Accessory

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 16) {
                HStack(spacing: 16) {
                    if let symbol = content.symbolName {
                        Image(systemName: symbol)
                            .font(.largeTitle.weight(.semibold))
                            .foregroundStyle(Theme.goodButton)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        if let distance = content.distance {
                            Text(distance)
                                .font(.title.bold())
                                .foregroundStyle(.white)
                        }
                        Text(content.instruction)
                            .font(.body.weight(.semibold))
                            .foregroundStyle(Theme.textOffWhite)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(content.accessibilityLabel)
                .accessibilityAddTraits(.updatesFrequently)
                accessory()
            }
            .padding(.leading, 20)
            .padding(.trailing, 12)
            .padding(.vertical, 12)
            // square where the tab joins, so the two read as one shape
            .background(.black, in: UnevenRoundedRectangle(
                topLeadingRadius: 16,
                bottomLeadingRadius: content.thenSymbolName == nil ? 16 : 0,
                bottomTrailingRadius: 16,
                topTrailingRadius: 16,
                style: .continuous
            ))
            if let then = content.thenSymbolName {
                HStack(spacing: 8) {
                    Text("Then")
                        .foregroundStyle(.white)
                    Image(systemName: then)
                        .foregroundStyle(Theme.goodButton)
                }
                .font(.body.weight(.semibold))
                .padding(.horizontal, 20)
                .padding(.vertical, 8)
                .background(Theme.darkGrey, in: UnevenRoundedRectangle(
                    bottomLeadingRadius: 16, bottomTrailingRadius: 16, style: .continuous
                ))
                // the banner's label already says it
                .accessibilityHidden(true)
            }
        }
    }
}

#Preview {
    ZStack(alignment: .top) {
        CameraBackdrop()
        VStack(spacing: 24) {
            DirectionBanner(content: DirectionBannerContent(
                symbolName: ManeuverKind.straight.symbolName, distance: "250 ft",
                instruction: "Continue on Skiles Walkway.", thenSymbolName: ManeuverKind.turnRight.symbolName,
                accessibilityLabel: "In 250 feet, continue on Skiles Walkway. Then turn right."
            )) {
                CircleIconButton(systemImage: "mappin.and.ellipse", label: "Map view") {}
            }
            DirectionBanner(content: DirectionBannerContent(
                symbolName: nil, distance: nil, instruction: "Finding a walking route to Clough Commons…",
                thenSymbolName: nil, accessibilityLabel: "Finding a walking route to Clough Commons…"
            )) {
                CircleIconButton(systemImage: "mappin.and.ellipse", label: "Map view") {}
            }
        }
        .padding(24)
    }
}
