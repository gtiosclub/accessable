import CoreGraphics
import Foundation

// Estimating an object's distance from the LiDAR readings inside its detection box (T7).

/// Knobs for `estimateDistance`.
struct DistanceEstimationTuning: Sendable {
    /// Do not report a distance unless this many readings remain after trimming.
    var minimumValidSampleCount: Int = 9
    /// Which quantile of the readings is the object's distance. Low, because what is in a
    /// box is the object in front of whatever is behind it: between a chair's legs, past a
    /// person's arms, through a bike's frame. The median of such a box lands on the wall
    /// behind once background fills half of it; the 25th percentile stays on the object.
    var nearQuantile: Float = 0.25
    /// The nearest readings dropped first, as a fraction: LiDAR's flying pixels at an
    /// object's edge sit between it and the camera and would otherwise pull the distance in.
    var nearTrimFraction: Float = 0.05
    /// Fraction of the box's width and height, centred, that is sampled first. A detection
    /// box also contains background (between a chair's legs, beside a person's arms); its
    /// centre is much more likely to be the object. The whole box is only used when the
    /// centre has too few readings.
    var coreFraction: CGFloat = 0.5

    static let `default` = DistanceEstimationTuning()

    init() {}
}

/// Estimates how far away the object in `region` is.
///
/// - Parameters:
///   - region: The object's box in normalized depth-map coordinates (top-left origin), as
///     produced by `sensorRect(fromUpright:)`. Parts outside the map are ignored.
///   - depth: The filtered depth map.
/// - Returns: The near-quantile depth along the optical axis in metres, with how many readings
///   supported it and how much they agreed; nil when the box has too little usable depth.
func estimateDistance(
    region: CGRect,
    in depth: DepthMap,
    tuning: DistanceEstimationTuning = .default
) -> DistanceEstimate? {
    let fraction = min(max(tuning.coreFraction, 0), 1)
    let core = region.insetBy(dx: region.width * (1 - fraction) / 2, dy: region.height * (1 - fraction) / 2)

    return robustDistance(depthSamples(in: core, of: depth), tuning: tuning)
        ?? robustDistance(depthSamples(in: region, of: depth), tuning: tuning)
}

/// Every reliable reading whose pixel overlaps `region`.
private func depthSamples(in region: CGRect, of depth: DepthMap) -> [Float] {
    let clipped = region.standardized.intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
    guard !clipped.isNull, !clipped.isEmpty else { return [] }

    let columns = pixelRange(clipped.minX, clipped.maxX, count: depth.width)
    let rows = pixelRange(clipped.minY, clipped.maxY, count: depth.height)

    var samples: [Float] = []
    samples.reserveCapacity(columns.count * rows.count)
    for row in rows {
        for column in columns {
            if let value = depth[column, row] { samples.append(value) }
        }
    }
    return samples
}

private func pixelRange(_ lower: CGFloat, _ upper: CGFloat, count: Int) -> Range<Int> {
    let start = max(0, min(count, Int((lower * CGFloat(count)).rounded(.down))))
    let end = max(start, min(count, Int((upper * CGFloat(count)).rounded(.up))))
    return start ..< end
}

/// The near quantile after dropping the nearest few readings, with the interquartile range of
/// what remains as the spread.
private func robustDistance(_ samples: [Float], tuning: DistanceEstimationTuning) -> DistanceEstimate? {
    let sorted = samples.sorted()
    let trimmed = Array(sorted.dropFirst(Int(Float(sorted.count) * tuning.nearTrimFraction)))
    guard trimmed.count >= tuning.minimumValidSampleCount else { return nil }

    return DistanceEstimate(
        meters: quantile(trimmed, tuning.nearQuantile),
        validSampleCount: trimmed.count,
        spread: quantile(trimmed, 0.75) - quantile(trimmed, 0.25)
    )
}
