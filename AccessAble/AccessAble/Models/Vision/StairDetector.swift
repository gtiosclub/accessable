import Foundation

// A flight of stairs in the forward ground profile (1.1 / T12).
//
// `detectElevationHazards` reports one hazard per riser, which reads a staircase going down
// as "Step down" — a kerb-sized warning for the most dangerous thing on a walk. This looks
// for the shape of a flight instead: the ground keeps climbing or falling steeply for over a
// metre, one riser at a time, with flat treads between. A ramp rises evenly, a single kerb is
// over within one bin, and a wall or a car jumps far more than a riser.
//
// Adapted from Resonate's `TerrainAnalyzer.findStairs` (chimkenIJ/resonate), on this
// pipeline's ground profile.

/// Knobs for `detectStairs`, in metres unless noted.
struct StairTuning: Sendable {
    /// Width of the bins the 0.1 m profile is regrouped into, about one tread.
    var binWidth: Float = 0.3
    /// The ground must keep climbing or falling for at least this far…
    var minimumRun: Float = 1.1
    /// …by at least this much in all…
    var minimumRise: Float = 0.4
    /// …and at least this steeply (rise over run). A compliant ramp is 0.083.
    var minimumGrade: Float = 0.35
    /// How much one bin may change to look like a riser. Each tread-width bin holds about one
    /// riser, now and then two; smooth slopes and noise change less, walls and cars more.
    var riserRange: ClosedRange<Float> = 0.06 ... 0.36
    /// Bins that must each look like a riser.
    var minimumRisers = 3
    /// How far a bin may step against the flight's direction before it isn't one flight.
    var backtrackTolerance: Float = 0.04
    /// The flight starts where the ground first leaves its level by more than this.
    var startChange: Float = 0.06
    /// Bins at most this far apart (in bin widths) still belong to one flight; a tread seen
    /// only at its front edge leaves gaps in the profile.
    var maximumBinGap: Float = 2.05
    /// Longest flight considered, in bins.
    var maximumBins = 8

    static let `default` = StairTuning()

    init() {}
}

/// A flight of stairs: the hazard to announce, and how far along the profile it runs.
struct StairFlight: Equatable, Sendable {
    /// `.stairsUp` or `.stairsDown`, at the distance where the ground first leaves its level.
    let hazard: ElevationHazard
    /// From the first riser to the end of the last bin that belongs to the flight, in metres.
    let span: ClosedRange<Float>
}

/// The nearest flight of stairs in `samples`, as a `.stairsUp` or `.stairsDown` hazard at the
/// distance where the ground first leaves its level; nil when there is none.
func detectStairs(samples: [GroundSample], tuning: StairTuning = .default) -> ElevationHazard? {
    detectStairFlight(samples: samples, tuning: tuning)?.hazard
}

/// The same, with the flight's extent, which `mergingStairs` needs.
///
/// Stairs going up rise past `GroundProfileTuning.maxGroundHeight` within two risers, so
/// give this a profile built with a higher limit (`GroundProfileTuning.stairs`).
func detectStairFlight(samples: [GroundSample], tuning: StairTuning = .default) -> StairFlight? {
    let usable = samples
        .filter { $0.forwardDistance.isFinite && $0.height.isFinite }
        .sorted { $0.forwardDistance < $1.forwardDistance }
    guard let first = usable.first else { return nil }

    // Tread-width bins, each the median of the profile inside it.
    struct Bin { var start: Float; var height: Float }
    var bins: [Bin] = []
    var start = (first.forwardDistance / tuning.binWidth).rounded(.down) * tuning.binWidth
    let end = usable.last!.forwardDistance
    while start <= end {
        let inside = usable.filter { $0.forwardDistance >= start && $0.forwardDistance < start + tuning.binWidth }
        if inside.count >= 2 { bins.append(Bin(start: start, height: median(inside.map(\.height)))) }
        start += tuning.binWidth
    }

    for i in bins.indices {
        var j = i
        while j + 1 < bins.count,
              bins[j + 1].start - bins[j].start <= tuning.binWidth * tuning.maximumBinGap,
              j - i < tuning.maximumBins {
            j += 1
            let run = bins[j].start - bins[i].start
            let rise = bins[j].height - bins[i].height
            guard run >= tuning.minimumRun, abs(rise) >= tuning.minimumRise,
                  abs(rise) / run >= tuning.minimumGrade else { continue }
            // Steadily one way, one riser at a time: no bin goes back against the flight, none
            // jumps more than a riser, and several look like one.
            let changes = (i ..< j).map { bins[$0 + 1].height - bins[$0].height }
            let steady = changes.allSatisfy { step in
                abs(step) <= tuning.riserRange.upperBound
                    && (rise > 0 ? step >= -tuning.backtrackTolerance : step <= tuning.backtrackTolerance)
            }
            let risers = changes.count { tuning.riserRange.contains(abs($0)) }
            guard steady, risers >= tuning.minimumRisers,
                  isStepped(usable, from: bins[i].start, to: bins[j].start + tuning.binWidth, rising: rise > 0)
            else { continue }
            // The flight starts where the ground first leaves the level it was at.
            let leaves = (i + 1 ... j).first { abs(bins[$0].height - bins[i].height) > tuning.startChange } ?? i
            let start = max(first.forwardDistance, bins[leaves].start)
            return StairFlight(
                hazard: ElevationHazard(type: rise > 0 ? .stairsUp : .stairsDown, distance: start, heightChange: rise),
                span: start ... max(start, bins[j].start + tuning.binWidth)
            )
        }
    }
    return nil
}

/// Stairs are flat treads with sudden risers between them; a steep slope (a bank, a ramp)
/// rises evenly. Looks at the 0.1 m profile: enough sudden changes, with flat steps between.
/// Without enough samples to tell, it isn't called stairs.
private func isStepped(_ samples: [GroundSample], from start: Float, to end: Float, rising: Bool) -> Bool {
    let heights = samples.filter { $0.forwardDistance >= start && $0.forwardDistance < end }.map(\.height)
    var flat = 0, jumps = 0, measured = 0
    for (a, b) in zip(heights, heights.dropFirst()) {
        measured += 1
        let change = rising ? b - a : a - b
        if abs(change) <= 0.03 { flat += 1 } else if change >= 0.08 { jumps += 1 }
    }
    return measured >= 6 && jumps >= 2 && flat >= jumps
}

/// `hazards` with a flight of stairs in place of the risers it is made of: single steps in the
/// flight's direction, inside its span, are dropped. A drop-off is never dropped, and nor is
/// anything before or past the flight: the landing's edge, a kerb at the bottom.
func mergingStairs(_ flight: StairFlight?, into hazards: [ElevationHazard], margin: Float = 0.15) -> [ElevationHazard] {
    guard let flight else { return hazards }
    let riser: ElevationHazardType = flight.hazard.type == .stairsUp ? .stepUp : .stepDown
    let within = (flight.span.lowerBound - margin) ... (flight.span.upperBound + margin)
    let kept = hazards.filter { !($0.type == riser && within.contains($0.distance)) }
    return (kept + [flight.hazard]).sorted { $0.distance < $1.distance }
}
