import ARKit
import Foundation
import Synchronization
import UIKit
import QuartzCore
import os
import simd

/// Owner: Computer Vision (1.1, 1.4). Turns one `ARFrame` into a `SceneObservation` and
/// the obstacle announcements it calls for.
///
/// `capturedImage` goes to the object model for people and objects (T13, T14). `sceneDepth` becomes
/// one filtered `DepthMap` (T6) that places those detections in the world (T5, T7) and is
/// unprojected into a point cloud for the floor fit (T10), geometric obstacles (T11) and
/// the ground profile behind kerb detection (T12). The floor is remembered between frames
/// (`FloorMemory`), so obstacles are still measured when no floor is in view — up against
/// a wall, say. Every obstacle's footprint feeds the clearance search (`assessPath`) that
/// says which way round is open. Obstacles that match a recognized object take its label,
/// every detection gets a stable track ID (T15), and the announcer (T16) decides what the
/// user should hear about the walking corridor (T9). Text (T17) is read on the side by
/// `TextReader` and attached as it becomes available.
///
/// Call `analyze` from one queue at a time — `ARSceneAnalyzer` calls it from its
/// latest-only processing queue. State that outlives a frame, or that the UI reads, lives
/// behind a `Mutex`.
final class ScenePerception: Sendable {
    struct Analysis: Sendable {
        let observation: SceneObservation
        let announcements: [AnnouncementEvent]
        /// `Detection.id`s of the detections inside the walking corridor this frame.
        let inPath: Set<UUID>
        /// Time spent in `analyze`, in milliseconds.
        let processingMilliseconds: Double
        /// Whether an OCR read was running while this frame was analyzed.
        let wasReadingText: Bool
    }

    /// How long one part of `analyze` took, for finding what makes a frame slow.
    struct StageTiming: Sendable, Equatable {
        let name: String
        let milliseconds: Double
    }

    /// What the live debug screen shows besides the observation itself.
    struct Diagnostics: Sendable {
        var floor: Plane3D?
        /// Signed height of the camera above the fitted floor, in metres. A good live
        /// sanity check on T10: held normally it should read roughly 1.1 to 1.5 m.
        var cameraHeight: Float?
        /// False when `floor` is remembered or assumed rather than fitted to this frame.
        var isFloorMeasured = false
        /// Where the open space is, when depth could tell.
        var path: PathAssessment?
        /// What "take me to…" is doing, while a request is active or just finished.
        var navigation: NavigationStatus?
        /// width / height of the frame once rotated upright. Overlays need it to map a
        /// normalized box onto an aspect-filled preview.
        var uprightAspectRatio: Float = 3.0 / 4.0
        /// Analysis rate and latency over the last few seconds (T20).
        var performance: PerformanceMetrics?
        /// Moving things predicted to reach the walking path (T34), soonest first. Shown on
        /// the Live detection screen, where an approach can be checked against what is
        /// actually happening in front of the tester.
        var approaching: [ApproachThreat] = []
        /// Groups of people (T35), nearest first.
        var crowds: [CrowdRegion] = []
        /// What the voice is currently warning about, so the screen shows the same thing.
        var warning: PathWarning?
        /// Where this frame's time went, in order.
        var stages: [StageTiming] = []
        /// The steering beep to play, nil when silent or sound cues are off.
        var steering: SteeringCue?
        /// What the ground ahead is, and how much of it, from segmentation.
        var surfaceAhead: (kind: SurfaceKind, share: Float)?
        /// Step downs and drop-offs segmentation showed to be flat floor, this frame.
        var hazardsDismissedBySurface = 0
        /// Where the user is relative to the sidewalk, once confirmed; `.unknown` indoors.
        var sidewalk: SidewalkSituation = .unknown
    }

    private let objectDetector: (any ObjectDetecting)?
    private let textReader: TextReader
    /// Ground segmentation; nil when the model isn't bundled.
    private let surfaceReader: SurfaceReader?
    private let surfaceAnnouncer = Mutex(SurfaceAnnouncer())
    /// Keeping to the sidewalk outdoors, from segmentation.
    private let sidewalkGuide = Mutex(SidewalkGuide())
    /// When a crosswalk was last confirmed: walking in the road is expected for a while after.
    private let lastCrosswalk = Mutex<TimeInterval>(-.infinity)
    private let cameraQualityEvaluator = CameraQualityEvaluator()
    private let cameraQualityState = Mutex(CameraQualityState())
    private let corridorWidth: Float
    private let corridorDistance: Float
    private let log = Logger(subsystem: "AccessAble", category: "ScenePerception")

    private let diagnosticsState = Mutex(Diagnostics())
    private let floorMemory = Mutex(FloorMemory())
    private let tracker = Mutex(ObjectTracker())
    private let announcer = Mutex(ObstacleAnnouncer())
    private let motion = Mutex(MotionTracker())
    private let approach = Mutex(ApproachAnnouncer())
    private let crowdAnnouncer = Mutex(CrowdAnnouncer())
    /// The user's own travel, so an object's world velocity can be turned into a velocity
    /// relative to them (T34).
    private let cameraMotion = Mutex(MotionHistory())
    private let frameTimer = Mutex(FrameTimer())
    private let occupancy = Mutex(LocalOccupancyMap())
    private let navigation = Mutex<NavigationGuide?>(nil)
    /// When the announcer last spoke about the path, so navigation cues keep out of its way.
    private let lastPathAnnouncement = Mutex<TimeInterval>(-.infinity)
    /// Sides something was approaching from last frame, for the path plan, which runs before
    /// this frame's are known.
    private let approachingSides = Mutex<Set<TurnSide>>([])
    /// Doors and windows from the classified mesh (T36), refreshed every few frames.
    private let structures = Mutex<[StructuralFeature]>([])
    private let structureFrameCount = Mutex(0)
    private let crosswalkConfirmer = Mutex(CrosswalkConfirmer())
    private let streetSignals = Mutex(StreetSignalAnnouncer())
    /// Signs read aloud in Read and Find (T17 / T29).
    private let signs = Mutex(SignAnnouncer())
    /// Set when a request arrives, consumed by the next frame, which knows the frame time.
    private let pendingNavigationQuery = Mutex<String??>(nil)
    private let clearanceTuning = PathClearanceTuning.default
    /// The user's danger bar and warning distance, read every frame.
    private let alertSettings: AlertSettings
    private let runtimeSettings: RuntimeSettings
    /// The filter the announcers were last set up with; a change starts them afresh.
    private let appliedFilter = Mutex<AlertFilter?>(nil)
    /// The single limit on camera speech across every announcer.
    private let speechBudget = Mutex(SpeechBudget())
    /// Slower than this, in metres per second, counts as standing still.
    private let walkingSpeed: Float = 0.3
    /// The camera's forward direction below this vertical component (about 53° below level)
    /// sees only the user's feet and the floor at them: the floor and the shoes read as
    /// obstacles, so path warnings wait until the phone is raised.
    private let lookingDownBelow: Float = -0.8
    /// What the Live screen is doing; decides which stages run and what is spoken.
    private let liveMode = Mutex(LiveMode.walk)
    /// Trips read signs in Walk too, so Maps can match building names to the route (LAND-5).
    private let readsLandmarkText = Mutex(false)

    init(
        objectDetector: (any ObjectDetecting)? = DETRObjectDetector.bundled(),
        textReader: TextReader = TextReader(),
        surfaceReader: SurfaceReader? = SurfaceReader(),
        corridorWidth: Float = WalkingCorridor.default.width,
        corridorDistance: Float = WalkingCorridor.default.maxDistance,
        alertSettings: AlertSettings = AlertSettings(),
        runtimeSettings: RuntimeSettings = RuntimeSettings()
    ) {
        self.alertSettings = alertSettings
        self.runtimeSettings = runtimeSettings
        self.objectDetector = objectDetector
        Self.warnIfModelMissing(objectDetector)
        self.textReader = textReader
        self.surfaceReader = surfaceReader
        self.corridorWidth = corridorWidth
        self.corridorDistance = corridorDistance
    }

    var diagnostics: Diagnostics { diagnosticsState.withLock { $0 } }

    /// Forgets everything carried between frames. Call when tracking restarts: world
    /// coordinates change, so the remembered floor and the announcement state are void.
    func reset() {
        floorMemory.withLock { $0.reset() }
        tracker.withLock { $0 = ObjectTracker() }
        announcer.withLock { $0 = ObstacleAnnouncer() }
        motion.withLock { $0.reset() }
        approach.withLock { $0 = ApproachAnnouncer() }
        crowdAnnouncer.withLock { $0 = CrowdAnnouncer() }
        cameraMotion.withLock { $0 = MotionHistory() }
        navigation.withLock { $0 = nil }
        pendingNavigationQuery.withLock { $0 = nil }
        occupancy.withLock { $0.reset() }
        lastPathAnnouncement.withLock { $0 = -.infinity }
        approachingSides.withLock { $0 = [] }
        cameraQualityState.withLock { $0 = CameraQualityState() }
        structures.withLock { $0 = [] }
        structureFrameCount.withLock { $0 = 0 }
        crosswalkConfirmer.withLock { $0 = CrosswalkConfirmer() }
        streetSignals.withLock { $0 = StreetSignalAnnouncer() }
        signs.withLock { $0 = SignAnnouncer() }
        surfaceAnnouncer.withLock { $0 = SurfaceAnnouncer() }
        sidewalkGuide.withLock { $0 = SidewalkGuide() }
        lastCrosswalk.withLock { $0 = -.infinity }
        appliedFilter.withLock { $0 = nil }
        speechBudget.withLock { $0 = SpeechBudget() }
        // Otherwise the rate is averaged over the time the camera was off, and reads ~1 fps.
        frameTimer.withLock { $0 = FrameTimer() }
    }

    var mode: LiveMode { liveMode.withLock { $0 } }

    /// Switches what runs and what is spoken, from the next analyzed frame.
    func setMode(_ mode: LiveMode) {
        liveMode.withLock { $0 = mode }
    }

    /// Reads text whatever the mode, from the next analyzed frame; reading only puts it on the observation, and
    /// Walk still doesn't speak signs.
    func setReadsLandmarkText(_ reads: Bool) {
        readsLandmarkText.withLock { $0 = reads }
    }

    /// Starts steering the user towards `query` ("the chair", "exit"), replacing any
    /// current request; nil cancels. Takes effect on the next analyzed frame.
    func navigate(to query: String?) {
        pendingNavigationQuery.withLock { $0 = .some(query) }
    }

    /// The "take me to…" request in effect: one waiting for the next frame, else the one being steered to.
    var navigationQuery: String? {
        if let pending = pendingNavigationQuery.withLock({ $0 }) { return pending }
        return navigation.withLock { $0?.query }
    }

    /// The current "take me to…" status, if any.
    var navigationStatus: NavigationStatus? { diagnostics.navigation }

    func analyze(_ frame: ARFrame, interfaceOrientation: UIInterfaceOrientation) -> Analysis {
        let start = CACurrentMediaTime()
        let imageOrientation = CGImagePropertyOrientation(cameraImageIn: interfaceOrientation)
        let upright = uprightSize(for: frame.camera.imageResolution, orientation: interfaceOrientation)
        var diagnostics = Diagnostics(uprightAspectRatio: Float(upright.width / upright.height))

        let depthMap = frame.sceneDepth.flatMap { DepthMap(depth: $0.depthMap, confidence: $0.confidenceMap) }
        // ARKit's smoothed depth, averaged over a few frames, for the ground: kerbs and stairs
        // stand still, and raw depth's speckle is what read as phantom kerbs. Raw depth stays
        // for everything that moves, which smoothing would show late.
        // Only where it agrees with this frame's raw depth: a pedestrian crossing leaves a
        // smoothed trail behind them, which would read as a bump in the ground.
        let groundDepthMap = frame.smoothedSceneDepth
            .flatMap { DepthMap(depth: $0.depthMap, confidence: $0.confidenceMap) }
            .map { smoothed in depthMap.map { smoothed.agreeing(with: $0) } ?? smoothed }
        let cameraTransform = frame.camera.transform

        var isMovingTooFast = false
        if case .limited(.excessiveMotion) = frame.camera.trackingState { isMovingTooFast = true }
        let cameraQualityInput = CameraQualityInput(
            forwardY: -cameraTransform.columns.2.y,
            ambientIntensity: frame.lightEstimate.map { Float($0.ambientIntensity) },
            sharpnessScore: imageSharpnessScore(frame.capturedImage),
            isMovingTooFast: isMovingTooFast
        )

        // Text is read later, on its own queue; give it this frame's depth so each sign
        // gets a world position that matches the frame it was read from.
        let textLocator: TextReader.Locator? = depthMap.map { depthMap in
            let intrinsics = depthIntrinsics(for: frame.camera, depth: depthMap)
            return { box in
                worldPosition(
                    ofRegion: imageOrientation.sensorRect(fromUpright: box), in: depthMap,
                    intrinsics: intrinsics, cameraTransform: cameraTransform
                )
            }
        }
        let mode = liveMode.withLock { $0 }
        // OCR only where text is wanted: Find and Read, any "take me to…" (room numbers), or a trip's landmarks.
        if mode.readsText || navigation.withLock({ $0 != nil }) || readsLandmarkText.withLock({ $0 }) {
            textReader.readIfDue(frame.capturedImage, orientation: imageOrientation, at: frame.timestamp, locate: textLocator)
        }
        let wasReadingText = textReader.isReading
        var lapStart = start
        func lap(_ name: String) {
            let now = CACurrentMediaTime()
            diagnostics.stages.append(StageTiming(name: name, milliseconds: (now - lapStart) * 1000))
            lapStart = now
        }
        lap("Setup")
        var recognized = recognizeObjects(in: frame.capturedImage, orientation: imageOrientation)
        lap("Objects")
        // T37: crosswalk stripes. Skipped when the phone points up and there's no ground in view.
        let lookingUp = -frame.camera.transform.columns.2.y > 0.3
        let stripes = lookingUp || !mode.watchesStreet ? nil : uprightLumaGrid(
            from: frame.capturedImage, orientation: imageOrientation,
            width: 96, height: max(Int(96 * upright.height / upright.width), 1)
        ).flatMap { detectCrosswalk(in: $0) }
        let crosswalkBox = crosswalkConfirmer.withLock { $0.update(stripes) }
        if crosswalkBox != nil { lastCrosswalk.withLock { $0 = frame.timestamp } }
        lap("Crosswalk")
        var obstacles: [Detection] = []
        var hazards: [ElevationHazard] = []
        var path: PathAssessment?
        var blockedAhead: BlockedAhead?
        // `Detection.id`s of everything inside the walking corridor this frame.
        var inPath = Set<UUID>()

        let corridor = corridor(for: frame.camera)
        // World space is gravity-aligned, so flattening onto world up gives a level
        // heading for bearings and the path test even before a floor has been found.
        let heading = corridor.flattened(ontoFloorNormal: [0, 1, 0]) ?? corridor

        // T36: walking the whole mesh is slow, so regroup it every 10th analyzed frame and
        // just re-measure the known doors and windows on the others.
        let refreshStructures = structureFrameCount.withLock { count in
            count += 1
            return count % 10 == 1
        }
        if refreshStructures {
            let features = structuralFeatures(from: classifiedFaceSamples(in: frame))
            structures.withLock { $0 = features }
        }
        let structureDetections = structuralDetections(
            structures.withLock { $0 }, heading: heading, camera: frame.camera,
            orientation: interfaceOrientation, viewportSize: upright
        )
        lap("Mesh")

        if let depthMap {
            let camera = frame.camera
            let intrinsics = depthIntrinsics(for: camera, depth: depthMap)
            let cloud = unprojectDepthMap(depthMap, intrinsics: intrinsics, cameraTransform: camera.transform)

            // T10 — the floor everything else is measured against. When none is in view
            // (close to a wall, the floor leaves the frame) the remembered one stands in.
            let floor = floorMemory.withLock {
                $0.update(fit: detectFloorPlane(points: cloud), cameraPosition: corridor.origin, at: frame.timestamp)
            }
            diagnostics.floor = floor.plane
            diagnostics.cameraHeight = floor.cameraHeight
            diagnostics.isFloorMeasured = floor.isMeasured

            // T5 + T7 — distance and direction for each recognized object. LiDAR reaches about
            // 5 m, less in sunlight; outdoors the car, cyclist or bus that matters is often past
            // that. Those fall back to the camera-only estimate (T33: floor contact and known
            // size), so approach warnings (T34) can follow vehicles from 25 m rather than 5.
            let cameraIntrinsics = capturedIntrinsics(for: camera)
            recognized = recognized.compactMap { detection in
                let region = imageOrientation.sensorRect(fromUpright: detection.boundingBox)
                let withoutDepth = { () -> Detection in
                    let (located, isInPath) = self.locatedWithoutDepth(
                        detection, floor: floor, heading: heading, orientation: imageOrientation,
                        intrinsics: cameraIntrinsics, cameraTransform: camera.transform
                    )
                    if isInPath { inPath.insert(detection.id) }
                    return located
                }
                guard let position = worldPosition(
                    ofRegion: region, in: depthMap, intrinsics: intrinsics, cameraTransform: camera.transform
                ) else { return withoutDepth() }
                // A "person" measured far beyond what their box allows is a poster or a
                // reflection. Nothing else is overruled: a near reading is the one to warn at.
                let sizeRange = ObjectSizePriors.prior(for: detection.label).flatMap {
                    distanceRange(box: detection.boundingBox, orientation: imageOrientation, prior: $0, intrinsics: cameraIntrinsics)
                }
                if judgeDepth(simd_distance(heading.origin, position), label: detection.label, sizeRange: sizeRange) == .reject {
                    return nil
                }
                var located = detection
                located.distance = Double(heading.distance(to: position))
                located.bearing = heading.bearing(to: position)
                located.worldPosition = position
                // Only things a walker can collide with are path hazards; a recognized cup
                // on a table is left to the geometry to judge.
                if heading.contains(position), detection.isHazard || detection.label == "person" {
                    inPath.insert(detection.id)
                }
                return located
            }

            // T11 — obstacles by geometry, no labels needed. Against a remembered floor
            // the tolerance is looser: the real floor may sit a few centimetres off it,
            // and must not become a knee-high obstacle.
            var obstacleTuning = ObstacleDetectionTuning.default
            if !floor.isMeasured { obstacleTuning.floorTolerance = 0.15 }
            let found = detectObstacles(points: cloud, floor: floor.plane, corridor: corridor, tuning: obstacleTuning)

            // The map remembers what has been seen; the plan reads the map, not the frame.
            let plan = occupancy.withLock { map in
                map.integrate(points: cloud, floor: floor.plane, cameraPosition: corridor.origin, floorIsMeasured: floor.isMeasured)
                // Moving things are only known later in the frame, so last frame's stand in.
                return planPath(
                    map: map, heading: heading, tuning: clearanceTuning,
                    preferredSide: runtimeSettings.routeSide, avoiding: approachingSides.withLock { $0 }
                )
            }
            path = plan
            blockedAhead = BlockedAhead(
                distance: plan.blockedDistance,
                position: plan.blockedDistance.map { heading.origin + heading.forward * $0 }
            )
            diagnostics.path = plan

            // What the sensor could see sideways at each distance, for naming walls.
            let coverage = coverageProfile(points: cloud, floor: floor.plane, corridor: corridor, lookAhead: clearanceTuning.lookAhead)

            obstacles = found
                .filter(\.intersectsWalkingCorridor)
                .compactMap {
                    detection(
                        for: $0, floor: floor.plane, coverage: coverage?.lateral(at: $0.forwardRange.lowerBound),
                        heading: heading, camera: camera, orientation: interfaceOrientation, viewportSize: upright
                    )
                }
            inPath.formUnion(obstacles.map(\.id))

            // T12 — kerbs and drop-offs in the surface itself. Only against a floor fitted
            // to this frame: a few centimetres of error in a remembered floor is a kerb.
            // Obstacles are cut out of the profile so a chair leg is not a step.
            if floor.isMeasured {
                let groundCloud = groundDepthMap.map {
                    unprojectDepthMap($0, intrinsics: depthIntrinsics(for: camera, depth: $0), cameraTransform: camera.transform)
                } ?? cloud
                let profile = groundProfile(points: groundCloud, floor: floor.plane, corridor: corridor, excluding: found)
                // Do not use `corridor.maxDistance` as `expectedMaxDistance`: it is where the
                // app wants to inspect, not evidence that LiDAR should have returned depth.
                // Until field recordings establish a reliable coverage model, a trailing
                // depth loss stays unclassified rather than becoming an urgent false drop-off.
                // A flight of stairs replaces the single risers it is made of. Its own profile
                // reaches higher, for stairs going up, and keeps the steps that T11 calls
                // obstacles.
                let stairProfile = groundProfile(points: groundCloud, floor: floor.plane, corridor: corridor, tuning: .stairs)
                hazards = mergingStairs(detectStairFlight(samples: stairProfile), into: detectElevationHazards(samples: profile))
            }
        } else {
            // T33 — no depth sensor. ARKit still tracks with true metric scale, so the sparse
            // feature cloud fits a floor (T10) and each detection's floor contact gives a
            // metric position. Known object sizes cross-check it. What needs a dense cloud —
            // geometric obstacles (T11), the occupancy map, the path plan and kerbs (T12) —
            // has nothing to run on and stays absent, so warnings here are about recognized
            // objects only.
            let camera = frame.camera
            let intrinsics = capturedIntrinsics(for: camera)
            let features = frame.rawFeaturePoints?.points ?? []
            // Feature points are sparse and cluster on texture, so a fit often fails. The
            // remembered floor, and failing that a level plane at the assumed camera height,
            // is what makes an estimate possible at all — at a wider uncertainty, which
            // `GroundContactTuning` charges for.
            let floor = floorMemory.withLock {
                $0.update(fit: detectFloorPlane(points: features), cameraPosition: corridor.origin, at: frame.timestamp)
            }
            diagnostics.floor = floor.plane
            diagnostics.cameraHeight = floor.cameraHeight
            diagnostics.isFloorMeasured = floor.isMeasured

            recognized = recognized.map { detection in
                let (located, isInPath) = locatedWithoutDepth(
                    detection, floor: floor, heading: heading, orientation: imageOrientation,
                    intrinsics: intrinsics, cameraTransform: camera.transform
                )
                if isInPath { inPath.insert(detection.id) }
                return located
            }
        }

        // Segmentation (walking only): the ground's material, read beside the pipeline.
        var surface: SurfaceMap?
        if mode.watchesStreet, let surfaceReader {
            surfaceReader.readIfDue(frame.capturedImage, orientation: imageOrientation, at: frame.timestamp)
            surface = surfaceReader.current(at: frame.timestamp)
        }
        // A "drop" with the same flat floor on both sides is a hole in depth, not an edge.
        if let surface, let height = diagnostics.cameraHeight, !hazards.isEmpty {
            let checked = checkingSurface(hazards) { ahead in
                let ground = heading.origin + heading.forward * ahead - SIMD3<Float>(0, height, 0)
                let point = frame.camera.projectPoint(ground, orientation: interfaceOrientation, viewportSize: upright)
                return surface.kind(at: CGPoint(x: point.x / upright.width, y: point.y / upright.height))
            }
            diagnostics.hazardsDismissedBySurface = zip(hazards, checked).count { $0.type != $1.type }
            hazards = checked
        }
        diagnostics.surfaceAhead = surface?.dominant(in: SurfaceMap.groundAhead)
        // The ground around the walking line in metres, for keeping to the sidewalk.
        let groundLayout: GroundLayout? = if let surface, let height = diagnostics.cameraHeight {
            GroundLayout(isOutdoors: surface.looksOutdoors, generation: surface.generation) { along, lateral in
                let ground = heading.origin + heading.forward * along + heading.right * lateral - SIMD3<Float>(0, height, 0)
                let point = frame.camera.projectPoint(ground, orientation: interfaceOrientation, viewportSize: upright)
                return surface.kind(at: CGPoint(x: point.x / upright.width, y: point.y / upright.height))
            }
        } else {
            nil
        }
        lap("Depth")
        let detections = tracker.withLock {
            $0.update(fuse(obstacles: obstacles, recognized: recognized), at: frame.timestamp)
        }
        var observed = detections
        if let crosswalkBox {
            observed.append(Detection(label: "crosswalk", confidence: 1, boundingBox: crosswalkBox, origin: .model, isHazard: false))
        }
        let recognizedText = textReader.currentText(at: frame.timestamp)
        let filter = alertSettings.filter
        let filterChanged = appliedFilter.withLock { applied in
            defer { applied = filter }
            return applied != filter
        }
        // T34 — what is moving toward the user. World velocities come from the tracks'
        // world positions; the user's own travel is taken out so walking toward a parked car
        // is not an approach, and a cyclist crossing ahead is one even while barely nearing.
        let userVelocity = cameraMotion.withLock { history -> SIMD3<Float> in
            history.record(position: corridor.origin, at: frame.timestamp)
            return history.motion?.velocity ?? .zero
        }
        let isUserMoving = simd_length(SIMD2(userVelocity.x, userVelocity.z)) >= walkingSpeed
        let motions = motion.withLock { $0.update(detections, at: frame.timestamp) }
        let threats = approachThreats(
            detections: detections, motions: motions,
            userVelocity: userVelocity, corridor: heading
        )
        // Not sent round an obstacle towards something coming from that side.
        let approaching = Set(threats.compactMap { threat -> TurnSide? in
            switch threat.bearing.side {
            case .slightlyLeft, .left: .left
            case .slightlyRight, .right: .right
            case .ahead, .behind: nil
            }
        })
        // Pointing at the user's feet: nothing in view is ahead of them, so no obstacle warning.
        let isLookingDown = cameraQualityInput.forwardY < lookingDownBelow
        var announcements = announcer.withLock {
            // Band indices mean different distances under a new filter, so start over.
            if filterChanged { $0 = ObstacleAnnouncer() }
            $0.alertFilter = filter
            let events = $0.announcements(
                for: isLookingDown ? [] : detections.map { ObstacleAlertInput(detection: $0, isInPath: inPath.contains($0.id)) },
                // Kerbs and drop-offs still count: looking down is when a step right ahead shows.
                hazards: hazards,
                path: isLookingDown ? nil : path,
                blockedAhead: isLookingDown ? nil : blockedAhead,
                at: frame.timestamp,
                isUserMoving: isUserMoving,
                now: .now,
                usesMetricUnits: runtimeSettings.usesMetricUnits,
                routeSide: runtimeSettings.routeSide,
                avoiding: approaching
            )
            return events
        }
        diagnostics.approaching = threats
        approachingSides.withLock { $0 = approaching }
        if mode.watchesStreet {
            announcements += approach.withLock {
                $0.alertFilter = filter
                return $0.announcements(for: threats, at: frame.timestamp, now: .now)
            }
        }

        // T35 — people grouped into crowds. Ambient, and never instead of T16: anyone
        // actually in the path is still announced as an obstacle.
        let crowds = detectCrowds(among: detections.filter { $0.label.lowercased() == "person" })
        diagnostics.crowds = crowds.crowds
        // Crowds and camera hints are only nice to know: below anything but the lowest bar.
        let crowdEvents = crowdAnnouncer.withLock { $0.announcements(for: crowds.crowds, at: frame.timestamp, now: .now, usesMetricUnits: runtimeSettings.usesMetricUnits) }
        if filter.allows(.low), mode.watchesStreet { announcements += crowdEvents }

        // T32 — camera aiming and image quality. Normal priority, so it never talks over a
        // path warning, and only once a problem has lasted a moment: the phone dips and
        // blurs for an instant with every step.
        let cameraFeedback = runtimeSettings.phoneAimingHelp ? cameraQualityEvaluator.evaluate(cameraQualityInput) : nil
        
        if shouldAnnounceCameraQuality(cameraFeedback, at: frame.timestamp),
           let cameraFeedback,
           filter.allows(.low),
           mode.givesCameraHints {
            announcements.append(
                AnnouncementEvent(
                    category: .system,
                    priority: .normal,
                    text: cameraFeedback.spokenText,
                    source: .system,
                    // Untagged: aiming help has its own switch (Phone Aiming Help), and none of
                    // the T50 topics is about holding the phone.
                    expiresAt: Date().addingTimeInterval(5),
                    dedupKey: "camera-quality-\(cameraFeedback.rawValue)"
                )
            )
        }

        // An approach warning holds navigation cues back in the same way a path warning does.
        if !announcements.isEmpty {
            lastPathAnnouncement.withLock { $0 = frame.timestamp }
        }
        if mode.watchesStreet {
            let sidewalk = sidewalkGuide.withLock { guide in
                let isCrossing = frame.timestamp - lastCrosswalk.withLock { $0 } < 15
                return (guide.announcements(for: groundLayout, isCrossing: isCrossing, at: frame.timestamp), guide.current)
            }
            diagnostics.sidewalk = sidewalk.1
            announcements += sidewalk.0
            announcements += surfaceAnnouncer.withLock { $0.announcements(for: surface, at: frame.timestamp) }
                .filter { _ in diagnostics.surfaceAhead.map { filter.allows(DangerLevel(of: $0.kind)) } ?? false }
                // Once the sidewalk guide knows where the user is, it says what the road means
                // for them ("Curb ahead", "Road close on your right"); "Road ahead" would repeat it.
                .filter { sidewalk.1 == .unknown || $0.dedupKey != "surface-ahead-road" }
        }
        if mode.announcesSigns {
            announcements += signs.withLock {
                $0.readsAllText = mode == .read
                return $0.announcements(for: recognizedText, heading: heading, at: frame.timestamp,
                                        usesMetricUnits: runtimeSettings.usesMetricUnits
                )
            }
        }
        if mode.watchesStreet {
            announcements += streetSignals.withLock {
                $0.announcements(for: observed.filter { filter.allows(DangerLevel(of: $0)) }, at: frame.timestamp, usesMetricUnits: runtimeSettings.usesMetricUnits)
            }
        }

        // "Take me to…": sightings go in, one instruction at a time comes out.
        if let pending = pendingNavigationQuery.withLock({ query in
            defer { query = nil }
            return query
        }) {
            navigation.withLock { $0 = pending.map { NavigationGuide(query: $0, at: frame.timestamp, usesMetricUnits: runtimeSettings.usesMetricUnits) } }
        }
        // Navigation cues hold back for a moment after a path warning; the warning matters more.
        let pathSpokeRecently = frame.timestamp - lastPathAnnouncement.withLock { $0 } < 2.5
        diagnostics.navigation = navigation.withLock { guide -> NavigationStatus? in
            guard guide != nil else { return nil }
            
            guide!.usesMetricUnits = runtimeSettings.usesMetricUnits
            
            // Mesh doors (T36) count too: "take me to the door" is the commonest request.
            let result = guide!.update(
                detections: detections + structureDetections, text: recognizedText, heading: heading, at: frame.timestamp
            )
            if let event = result.announcement, !pathSpokeRecently || event.priority >= .high {
                announcements.append(event)
            }
            return result.status
        }
        lap("Warnings")
        let end = CACurrentMediaTime()
        diagnostics.performance = frameTimer.withLock { timer in
            timer.record(start: start, end: end)
            return timer.metrics
        }
        // Every announcer has had its say; now the one shared limit on how much is spoken.
        // Outside Walk only "Stop" gets through from the obstacle announcers.
        announcements = announcements.filter(mode.admits)
        // What the engine would refuse (Passive verbosity hears only high and above) is not
        // passed on either, so the announcer undoes it and the first warning the user can
        // hear is the one that carries the way round, rather than a buzz after a silence.
        if let profile = runtimeSettings.guidanceProfile {
            announcements = announcements.filter(profile.allows)
        }
        announcements = speechBudget.withLock { $0.admit(announcements, at: frame.timestamp) }
        // A warning the budget held back is undone, so the announcer tries it again next frame:
        // it is said once per obstacle, and a dropped one would otherwise never be heard.
        // The screen and the steering beep follow only what was passed on to be said.
        let warning = announcer.withLock { announcer -> PathWarning? in
            announcer.delivered(announcements)
            return announcer.currentWarning
        }
        diagnostics.warning = warning
        // Not while reading or describing: the user isn't walking a route, and Describe
        // listens through the microphone.
        if alertSettings.soundCues, mode == .walk || mode == .find {
            diagnostics.steering = SteeringCue(warning: warning, warningDistance: filter.maximumDistance)
        }
        approach.withLock { $0.delivered(announcements) }
        diagnosticsState.withLock { $0 = diagnostics }

        let observation = SceneObservation(
            timestamp: .now,
            detections: observed + structureDetections,
            ground: groundSurface(for: hazards),
            recognizedText: recognizedText,
            elevationHazards: hazards,
            hasMetricDepth: depthMap != nil
        )
        return Analysis(
            observation: observation,
            announcements: announcements,
            inPath: inPath,
            processingMilliseconds: (end - start) * 1000,
            wasReadingText: wasReadingText || textReader.isReading
        )
    }
}

// MARK: - Helpers

private extension ScenePerception {
    /// People (T14) and everything else the object model knows (T13), in upright coordinates.
    /// One model for both: Vision's human-rectangle detector, which people used to come from,
    /// is weaker than the object model's own person class and cost a second pass per frame.
    func recognizeObjects(in image: CVPixelBuffer, orientation: CGImagePropertyOrientation) -> [Detection] {
        guard let objectDetector else { return [] }
        do {
            return try objectDetector.detect(pixelBuffer: image, orientation: orientation)
        } catch {
            log.error("object detection failed: \(error.localizedDescription, privacy: .public)")
            return []
        }
    }

    /// The RF-DETR models are not in git (`sh Scripts/download-models.sh --rfdetr`). Without
    /// them the app quietly falls back to D-FINE nano, which finds about a fifth fewer of the
    /// things it warns about, so say so where a developer will see it.
    static func warnIfModelMissing(_ detector: (any ObjectDetecting)?) {
        let log = Logger(subsystem: "AccessAble", category: "ScenePerception")
        guard let detector = detector as? DETRObjectDetector else {
            log.fault("No object detection model is bundled: nothing will be recognized. Run sh Scripts/download-models.sh --rfdetr")
            return
        }
        if !detector.modelName.hasPrefix("rfdetr") {
            log.fault("Running \(detector.modelName, privacy: .public), not RF-DETR: detection is weaker. Run sh Scripts/download-models.sh --rfdetr and rebuild.")
        }
    }

    /// T33 — places a recognized object without depth: where its box meets the floor, cross-
    /// checked against the object's known size. Used on phones without LiDAR, and on LiDAR
    /// phones for whatever is beyond the sensor's reach. `intrinsics` describe the captured
    /// image. Returns the detection (unchanged when nothing could be estimated) and whether it
    /// stands in the walking corridor.
    func locatedWithoutDepth(
        _ detection: Detection,
        floor: FloorEstimate,
        heading: WalkingCorridor,
        orientation: CGImagePropertyOrientation,
        intrinsics: CameraIntrinsics,
        cameraTransform: simd_float4x4
    ) -> (Detection, isInPath: Bool) {
        let contact = groundContactDistance(
            box: detection.boundingBox, orientation: orientation, floor: floor,
            corridor: heading, intrinsics: intrinsics, cameraTransform: cameraTransform
        )
        let sizeRange = ObjectSizePriors.prior(for: detection.label).flatMap {
            distanceRange(box: detection.boundingBox, orientation: orientation, prior: $0, intrinsics: intrinsics)
        }
        guard let estimate = combinedDistance(groundContact: contact, sizeRange: sizeRange) else {
            return (detection, false)
        }
        // With a floor contact the position is known outright; from size alone the object is
        // placed along the ray through its box, which still gives a usable bearing and in-path test.
        let centre = orientation.sensorPoint(
            fromUpright: CGPoint(x: detection.boundingBox.midX, y: detection.boundingBox.midY)
        )
        let position = contact?.position ?? worldPoint(
            sensorPoint: centre, atDistance: Float(estimate.meters),
            intrinsics: intrinsics, cameraTransform: cameraTransform
        )
        var located = detection
        located.distance = estimate.meters
        located.distanceAccuracy = estimate.accuracy
        located.worldPosition = position
        guard let position else { return (located, false) }
        located.bearing = heading.bearing(to: position)
        let isInPath = heading.contains(position) && (detection.isHazard || detection.label == "person")
        return (located, isInPath)
    }

    /// True when `feedback` has held for `CameraQualityState.persistence` and the same
    /// problem was not spoken within `repeatInterval`. Nil (all good) resets the wait.
    func shouldAnnounceCameraQuality(_ feedback: CameraQualityFeedback?, at timestamp: TimeInterval) -> Bool {
        cameraQualityState.withLock { state in
            guard let feedback else {
                state.current = nil
                return false
            }
            if state.current?.feedback != feedback {
                state.current = (feedback, timestamp)
            }
            guard let since = state.current?.since,
                  timestamp - since >= CameraQualityState.persistence,
                  state.lastSpoken?.feedback != feedback
                    || timestamp - (state.lastSpoken?.at ?? -.infinity) >= CameraQualityState.repeatInterval
            else { return false }
            state.lastSpoken = (feedback, timestamp)
            return true
        }
    }

    /// The corridor straight ahead of the camera. The detectors re-orthogonalize these
    /// axes onto the floor plane themselves, so passing the raw camera axes is fine.
    func corridor(for camera: ARCamera) -> WalkingCorridor {
        let transform = camera.transform
        let position = SIMD3(transform.columns.3.x, transform.columns.3.y, transform.columns.3.z)
        // A camera looks along its own -Z.
        let forward = -SIMD3(transform.columns.2.x, transform.columns.2.y, transform.columns.2.z)
        let right = SIMD3(transform.columns.0.x, transform.columns.0.y, transform.columns.0.z)

        return WalkingCorridor(
            origin: position,
            forward: forward,
            right: right,
            width: corridorWidth,
            maxDistance: corridorDistance
        )
    }

    /// Intrinsics for the captured image itself, unscaled. T33 works against the camera
    /// image because without a depth sensor there is no depth map to scale them to.
    func capturedIntrinsics(for camera: ARCamera) -> CameraIntrinsics {
        CameraIntrinsics(
            focalX: camera.intrinsics[0][0],
            focalY: camera.intrinsics[1][1],
            principalX: camera.intrinsics[2][0],
            principalY: camera.intrinsics[2][1],
            imageWidth: Int(camera.imageResolution.width),
            imageHeight: Int(camera.imageResolution.height)
        )
    }

    /// ARKit's intrinsics describe the captured image, which is far larger than the depth
    /// map. Using them unscaled gives a point cloud that looks plausible and is quietly wrong.
    func depthIntrinsics(for camera: ARCamera, depth: DepthMap) -> CameraIntrinsics {
        CameraIntrinsics(
            focalX: camera.intrinsics[0][0],
            focalY: camera.intrinsics[1][1],
            principalX: camera.intrinsics[2][0],
            principalY: camera.intrinsics[2][1],
            imageWidth: Int(camera.imageResolution.width),
            imageHeight: Int(camera.imageResolution.height)
        ).scaled(toWidth: depth.width, height: depth.height)
    }

    /// Wraps a geometric obstacle as a `Detection`, named by its shape ("wall", "pole"…)
    /// and projected back into normalized image space so the UI can draw a box around it.
    func detection(
        for obstacle: GeometricObstacle,
        floor: Plane3D,
        coverage: ClosedRange<Float>?,
        heading: WalkingCorridor,
        camera: ARCamera,
        orientation: UIInterfaceOrientation,
        viewportSize: CGSize
    ) -> Detection? {
        guard let box = projectedBoundingBox(
            obstacle: obstacle, floor: floor, corridor: heading,
            camera: camera, orientation: orientation, viewportSize: viewportSize
        ) else { return nil }

        return Detection(
            label: obstacle.kind(coverage: coverage).label,
            confidence: 1,
            boundingBox: box,
            distance: Double(obstacle.nearestDistance),
            bearing: heading.bearing(to: obstacle.center),
            origin: .geometric,
            isHazard: true,
            worldPosition: obstacle.center
        )
    }

    func projectedBoundingBox(
        obstacle: GeometricObstacle,
        floor: Plane3D,
        corridor: WalkingCorridor,
        camera: ARCamera,
        orientation: UIInterfaceOrientation,
        viewportSize: CGSize
    ) -> CGRect? {
        let up = floor.normal
        let right = corridor.right
        let forward = corridor.forward
        let halfWidth = max(obstacle.width, 0.05) / 2
        // The obstacle's footprint depth isn't measured, so reuse its width for it.
        let halfDepth = halfWidth
        // `center` is the cluster centroid and `height` is the top above the floor, so
        // span from the floor up to the top rather than symmetrically about the centroid.
        let base = obstacle.center - up * distanceFromPlane(point: obstacle.center, plane: floor)

        var minPoint = CGPoint(x: CGFloat.greatestFiniteMagnitude, y: CGFloat.greatestFiniteMagnitude)
        var maxPoint = CGPoint(x: -CGFloat.greatestFiniteMagnitude, y: -CGFloat.greatestFiniteMagnitude)
        var projectedAny = false

        for dx in [-halfWidth, halfWidth] {
            for dz in [-halfDepth, halfDepth] {
                for dy in [Float(0), obstacle.height] {
                    let corner = base + right * dx + forward * dz + up * dy
                    // Points behind the camera project to nonsense.
                    guard simd_dot(corner - corridor.origin, forward) > 0.05 else { continue }

                    let projected = camera.projectPoint(
                        corner, orientation: orientation, viewportSize: viewportSize
                    )
                    guard projected.x.isFinite, projected.y.isFinite else { continue }
                    projectedAny = true
                    minPoint.x = min(minPoint.x, projected.x)
                    minPoint.y = min(minPoint.y, projected.y)
                    maxPoint.x = max(maxPoint.x, projected.x)
                    maxPoint.y = max(maxPoint.y, projected.y)
                }
            }
        }
        guard projectedAny, viewportSize.width > 0, viewportSize.height > 0 else { return nil }

        func clamp(_ value: CGFloat) -> CGFloat { min(max(value, 0), 1) }
        let x0 = clamp(minPoint.x / viewportSize.width)
        let x1 = clamp(maxPoint.x / viewportSize.width)
        let y0 = clamp(minPoint.y / viewportSize.height)
        let y1 = clamp(maxPoint.y / viewportSize.height)
        guard x1 > x0, y1 > y0 else { return nil }

        // projectPoint already returns upright, origin-top-left viewport coordinates,
        // which is exactly what `Detection.boundingBox` is documented to hold.
        return CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
    }

    func groundSurface(for hazards: [ElevationHazard]) -> GroundSurface {
        if hazards.contains(where: { $0.type == .dropOff }) { return .dropOff }
        if hazards.contains(where: { $0.type == .stairsUp || $0.type == .stairsDown }) { return .stairs }
        if hazards.count(where: { $0.type == .stepUp || $0.type == .stepDown }) >= 3 { return .stairs }
        return .unknown
    }

    /// Captured-image size rotated into the orientation the UI is showing.
    func uprightSize(for resolution: CGSize, orientation: UIInterfaceOrientation) -> CGSize {
        switch orientation {
        case .landscapeLeft, .landscapeRight: resolution
        default: CGSize(width: resolution.height, height: resolution.width)
        }
    }
}

/// When camera-quality feedback (T32) started and was last spoken.
private struct CameraQualityState: Sendable {
    /// A problem must last this long, in seconds, before it is spoken.
    static let persistence: TimeInterval = 1
    /// The same problem is repeated at most this often, in seconds.
    static let repeatInterval: TimeInterval = 10

    var current: (feedback: CameraQualityFeedback, since: TimeInterval)?
    var lastSpoken: (feedback: CameraQualityFeedback, at: TimeInterval)?
}
