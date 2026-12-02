import CoreGraphics
import Foundation
import simd

/// Gives detections stable identities across frames, and holds each one back until it has
/// been seen enough to believe. Owner: Computer Vision (1.1 / task T15).
///
/// Each frame's detections are matched to existing tracks, greedily, best pairs first:
/// - by box overlap (IoU) when the labels agree. The generic geometric labels ("obstacle",
///   "wall", "pole", "low obstacle") agree with any label: whether a geometric obstacle gets
///   a model label depends on the model seeing it that frame.
/// - by box overlap at `relabelIoU` when two specific labels differ: a model flips between
///   similar classes (car / truck, chair / bench), and that is the same object, not a new one.
/// - by world position, within `maximumWorldGap`, when the boxes don't overlap but both
///   have one: turning the phone moves the box, not the object.
///
/// A track is confirmed once it has been seen in `confirmHits` of the last `window` frames
/// (`cautiousConfirmHits` for people and vehicles, the commonest false alarms), and only
/// confirmed tracks are returned: one frame of a wrong detection says nothing. Two kinds pass
/// at once, tracked but not held back: geometric obstacles, which the depth itself measured
/// and the announcer confirms again, and anything within `immediateDistance`, where the
/// frames a confirmation takes are the frames there are to stop in. Its label is
/// the one it has been seen as most often, and a new label must outvote the current one, so a
/// stray guess can't rename it. A specific label always beats a generic one.
///
/// Adapted in part from Resonate's `ObstacleTracker` (chimkenIJ/resonate). Feed frames in
/// timestamp order.
struct ObjectTracker: Sendable {
    /// Boxes with agreeing labels must overlap at least this much (IoU) to be the same object.
    var minimumIoU: CGFloat = 0.3
    /// The overlap two different specific labels need to be the same object.
    var relabelIoU: CGFloat = 0.5
    /// Horizontal metres between world positions within which a detection is the same object.
    var maximumWorldGap: Float = 0.5
    /// Frames of history kept per track.
    var window = 5
    /// Sightings in `window` that confirm a track.
    var confirmHits = 3
    /// The same for `cautiousLabels`.
    var cautiousConfirmHits = 4
    var cautiousLabels: Set<String> = sizeCheckedLabels
    /// Detections this near, in metres, are passed on unconfirmed.
    var immediateDistance: Double = 1.5
    /// An unconfirmed track not seen for this long, in seconds, is dropped; longer when frames
    /// come slowly (`slowFrameAllowance` frame gaps), so a hot or throttled phone still
    /// confirms things.
    var maximumAge: TimeInterval = 0.6
    var slowFrameAllowance: Double = 2.5
    /// A confirmed one is kept longer, so a few missed frames don't make it a new object
    /// that has to be confirmed (and announced) all over again.
    var confirmedMaximumAge: TimeInterval = 1.5

    private struct Track {
        var votes: [String: Int]
        /// The newest generic label, for a track no model has named.
        var shape: String
        var boundingBox: CGRect
        var worldPosition: SIMD3<Float>?
        var lastSeen: TimeInterval
        /// Seen in each of the last frames, newest last.
        var hits: [Bool]
        var isConfirmed = false

        /// The most-seen specific label, or the shape's when there is none. Ties keep the
        /// label already shown, so a new one has to outvote it.
        var label: String
    }

    private var tracks: [UUID: Track] = [:]
    private var lastUpdate: TimeInterval?
    /// The recent gap between frames, smoothed.
    private var frameGap: TimeInterval = 0

    init() {}

    /// IDs of the objects currently being tracked, confirmed or not, including ones briefly
    /// out of view.
    var activeTrackIDs: Set<UUID> { Set(tracks.keys) }

    /// Matches one frame's detections against the tracks.
    ///
    /// - Parameter timestamp: The frame's capture time in seconds, e.g. `ARFrame.timestamp`.
    /// - Returns: the detections whose tracks are confirmed, in their original order, each
    ///   with `trackID` and the track's label.
    mutating func update(_ detections: [Detection], at timestamp: TimeInterval) -> [Detection] {
        if let lastUpdate, timestamp > lastUpdate {
            let gap = timestamp - lastUpdate
            frameGap = frameGap == 0 ? gap : frameGap + (gap - frameGap) * 0.3
        }
        lastUpdate = timestamp
        let unconfirmedAge = max(maximumAge, frameGap * slowFrameAllowance)
        let confirmedAge = max(confirmedMaximumAge, frameGap * slowFrameAllowance * 2)
        tracks = tracks.filter { _, track in
            timestamp - track.lastSeen <= (track.isConfirmed ? confirmedAge : unconfirmedAge)
        }

        var candidates: [(score: Double, trackID: UUID, index: Int)] = []
        for (trackID, track) in tracks {
            for (index, detection) in detections.enumerated() {
                if let score = matchScore(track, detection) { candidates.append((score, trackID, index)) }
            }
        }
        candidates.sort {
            if $0.score != $1.score { return $0.score > $1.score }
            if $0.trackID != $1.trackID { return $0.trackID.uuidString < $1.trackID.uuidString }
            return $0.index < $1.index
        }

        var trackForDetection: [Int: UUID] = [:]
        var matchedTracks = Set<UUID>()
        for candidate in candidates
        where trackForDetection[candidate.index] == nil && !matchedTracks.contains(candidate.trackID) {
            trackForDetection[candidate.index] = candidate.trackID
            matchedTracks.insert(candidate.trackID)
        }

        for id in tracks.keys where !matchedTracks.contains(id) {
            tracks[id]!.hits = Array((tracks[id]!.hits + [false]).suffix(window))
        }

        var confirmed: [Detection] = []
        for (index, detection) in detections.enumerated() {
            let id = trackForDetection[index] ?? UUID()
            var track = tracks[id] ?? Track(
                votes: [:], shape: detection.label, boundingBox: detection.boundingBox,
                lastSeen: timestamp, hits: [], label: detection.label
            )
            observe(detection, into: &track, at: timestamp)
            tracks[id] = track
            let passesAtOnce = detection.origin != .model || (detection.distance ?? .infinity) <= immediateDistance
            guard track.isConfirmed || passesAtOnce else { continue }
            var tracked = detection
            tracked.trackID = id
            tracked.label = track.label
            confirmed.append(tracked)
        }
        return confirmed
    }

    private func observe(_ detection: Detection, into track: inout Track, at timestamp: TimeInterval) {
        track.boundingBox = detection.boundingBox
        track.lastSeen = timestamp
        track.hits = Array((track.hits + [true]).suffix(window))
        if let position = detection.worldPosition {
            // Box edges jitter from frame to frame; smooth the position a little.
            track.worldPosition = track.worldPosition.map { $0 + (position - $0) * 0.5 } ?? position
        }
        if detection.hasGenericLabel {
            track.shape = detection.label
        } else {
            track.votes[detection.label, default: 0] += 1
        }
        if let best = track.votes.max(by: { $0.value < $1.value || ($0.value == $1.value && $0.key > $1.key) }) {
            if best.key != track.label, best.value > (track.votes[track.label] ?? 0) { track.label = best.key }
        } else {
            track.label = track.shape
        }
        let needed = cautiousLabels.contains(track.label.lowercased()) ? cautiousConfirmHits : confirmHits
        if !track.isConfirmed, track.hits.count(where: { $0 }) >= needed { track.isConfirmed = true }
    }

    /// How well `detection` fits `track`, higher is better; nil when it can't be the same.
    private func matchScore(_ track: Track, _ detection: Detection) -> Double? {
        let agrees = track.label == detection.label || track.votes[detection.label] != nil
            || Detection.genericLabels.contains(track.label) || detection.hasGenericLabel
        let iou = track.boundingBox.intersectionOverUnion(with: detection.boundingBox)
        if iou > 0, iou >= (agrees ? minimumIoU : relabelIoU) {
            // A different label has to win on overlap against any track that agrees.
            return 1 + Double(iou) - (agrees ? 0 : 0.5)
        }
        guard agrees, let a = track.worldPosition, let b = detection.worldPosition else { return nil }
        let gap = simd_length(SIMD2(a.x - b.x, a.z - b.z))
        return gap <= maximumWorldGap ? 1 - Double(gap) : nil
    }
}

extension Detection {
    /// The label of a geometric obstacle no model has recognized and whose shape says
    /// nothing more specific.
    static let obstacleLabel = "obstacle"

    /// Every label geometry alone can give (`GeometricObstacle.Kind`). Compatible with any
    /// specific label when tracking, since the same object may be recognized one frame and
    /// not the next.
    static let genericLabels: Set<String> = Set(GeometricObstacle.Kind.allCases.map(\.label))

    var hasGenericLabel: Bool { Self.genericLabels.contains(label) }
}
