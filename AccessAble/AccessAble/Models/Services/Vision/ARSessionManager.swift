import ARKit
import CoreVideo
import Foundation
import Synchronization
import os

/// Owner: Computer Vision (1.4 / tasks T1, T2). The app's one ARKit session.
///
/// iOS gives the camera to one session at a time, so every module that needs camera frames
/// or the device pose subscribes here rather than running its own `ARSession`.
///
/// The session runs gravity-aligned world tracking, or during a trip geo-tracking (AR-2), whose
/// east-up-south world keeps +Y up too; the floor fit and walking corridor assume it. On LiDAR
/// devices it adds `sceneDepth` (T2), and smoothed scene depth for the ground alone: it
/// averages several frames, which steadies kerbs and stairs but would show anything moving
/// toward the user late, so obstacles and people stay on raw `sceneDepth`. During trips, where Apple
/// has imagery, it geo-tracks instead (AR-2); +Y is still up there.
///
/// Threading: frames arrive on a private serial queue, one at a time and in order, and
/// handlers run on that queue. Handlers must return quickly and must not keep the `ARFrame`
/// — ARKit reuses a small pool of frame buffers and stalls when they are retained. Heavy
/// work belongs behind `LatestOnlyProcessor`.
///
/// `@unchecked Sendable` because `ARSession` and `ARFrame` are not `Sendable`. It is safe
/// because all mutable state is behind a `Mutex`, the session is only configured from the
/// main actor, and frames are only delivered on `frameQueue`.
final class ARSessionManager: NSObject, @unchecked Sendable {
    typealias FrameHandler = @Sendable (ARFrame) -> Void

    struct Subscription: Hashable, Sendable {
        fileprivate let id: UUID
    }

    /// Exposed so a preview view (`ARSCNView`) can render this exact session. Touch it only
    /// from the main actor.
    let session = ARSession()

    /// False in the Simulator and on devices without world tracking.
    static var isSupported: Bool { ARWorldTrackingConfiguration.isSupported }

    /// True on devices with a LiDAR scanner, where frames carry `sceneDepth`.
    let isDepthSupported = ARWorldTrackingConfiguration.supportsFrameSemantics(.sceneDepth)

    /// True on devices that can build the classified mesh (T36), which need LiDAR too.
    let isMeshSupported = ARWorldTrackingConfiguration.supportsSceneReconstruction(.meshWithClassification)

    private let frameQueue = DispatchQueue(label: "AccessAble.ARSessionManager.frames", qos: .userInteractive)
    private let handlers = Mutex<[UUID: FrameHandler]>([:])
    private let health = Mutex(FrameHealthCheck())
    private let trackingState = Mutex("not started")
    private let status = Mutex(GuidanceStatus.idle)
    private let statusBroadcaster = Broadcaster<GuidanceStatus>(replaysLatest: true)
    private let recoveryTimeout = Mutex<Task<Void, Never>?>(nil)
    /// Whether the classified mesh (T36) is wanted. Building it is heavy enough to pull the
    /// camera from 60 to about 34 fps and slow every analyzed frame, and only "take me to…"
    /// uses it (to find doors), so it runs only while that is active.
    private let wantsMesh = Mutex(false)
    @MainActor private var cameraOwnership = CameraOwnershipState()
    private let pausedForCall = Mutex(false)
    var isPausedForCall: Bool { pausedForCall.withLock { $0 } }
    /// How many trip holders want the next `start()` to geo-track (AR-2); each asks only where
    /// geo-tracking is available.
    private let geoTrackingRequests = Mutex(0)
    /// Apple's last availability answer, found in the background so a trip's camera needn't wait on it.
    private let geoAvailability = Mutex<GeoAvailability?>(nil)
    /// The background check in flight, so overlapping requests share it.
    private let geoAvailabilityCheck = Mutex(GeoAvailabilityChecks())
    /// Times out the availability check and relocalization.
    private let clock: any Clock<Duration>
    /// Dates availability answers, so they go stale.
    private let now: @Sendable () -> Date
    /// What the running session uses; nil while stopped or a call has the camera.
    private let runningTracking = Mutex<SessionTracking?>(nil)
    private let geoBroadcaster = Broadcaster<GeoTrackingUpdate>()
    /// Which run geo updates may come from. A geo update is sent only from a frame captured
    /// during the current geo-tracking run, and only if no start, stop or call has happened
    /// since: checked under this lock, which `.stopped` is also sent under, so no update lands
    /// after the `.stopped` that ended its run.
    private let geoSession = Mutex(GeoSession())
    /// Frame timestamp of the last geo update sent.
    private let lastGeoUpdate = Mutex<TimeInterval>(-.infinity)
    private let log = Logger(subsystem: "AccessAble", category: "ARSessionManager")

    /// How long ARKit is given to relocalize after an interruption before guidance is
    /// declared stopped (T27), which `GuidanceRecovery` answers with a fresh start.
    /// Relocalization normally lands in a second or two, but outdoors at night, with little
    /// detail in view, it can take several; 5 s declared working sessions lost.
    static let relocalizationTimeout: Duration = .seconds(10)

    init(clock: any Clock<Duration> = ContinuousClock(), now: @escaping @Sendable () -> Date = { .now }) {
        self.clock = clock
        self.now = now
        super.init()
    }

    // MARK: - Lifecycle

    /// Starts world tracking, or geo-tracking when it is wanted and the mesh isn't. Calling it
    /// while running restarts tracking from scratch.
    @MainActor
    func start() throws {
        guard ARWorldTrackingConfiguration.isSupported else {
            setStatus(.unavailable)
            throw ARSessionManagerError.worldTrackingUnsupported
        }
        // New AR clients can register during a call, but must not take LiveKit's camera.
        guard cameraOwnership.requestARStart() else { return }
        runSession()
    }

    /// Runs tracking from scratch, choosing it afresh. Only where world tracking is supported
    /// and no call has the camera.
    @MainActor
    private func runSession() {
        let wantsMesh = wantsMesh.withLock { $0 }
        let geoWanted = geoTrackingRequests.withLock { $0 > 0 } && Self.isGeoTrackingSupported
        let tracking = SessionTracking.choose(geoWanted: geoWanted, meshWanted: wantsMesh, meshSupported: isMeshSupported)
        let configuration: ARConfiguration = switch tracking {
        case .world: worldTrackingConfiguration(mesh: wantsMesh)
        case .geo: geoTrackingConfiguration()
        }

        health.withLock { $0.reset() }
        cancelRecoveryTimeout()
        setRunningTracking(tracking)
        lastGeoUpdate.withLock { $0 = -.infinity }
        session.delegate = self
        session.delegateQueue = frameQueue
        session.run(configuration, options: [.resetTracking, .removeExistingAnchors])
        setStatus(.running)
    }

    private func worldTrackingConfiguration(mesh: Bool) -> ARWorldTrackingConfiguration {
        let configuration = ARWorldTrackingConfiguration()
        configuration.worldAlignment = .gravity
        configuration.planeDetection = []
        pinWideCamera(configuration, from: ARWorldTrackingConfiguration.supportedVideoFormats)
        if isDepthSupported {
            configuration.frameSemantics.insert(.sceneDepth)
            // For the ground only (kerbs, stairs); see `ScenePerception`.
            if ARWorldTrackingConfiguration.supportsFrameSemantics(.smoothedSceneDepth) {
                configuration.frameSemantics.insert(.smoothedSceneDepth)
            }
        } else {
            log.notice("sceneDepth unsupported; running without LiDAR depth")
        }
        // T36: classified mesh for doors and windows, only while something needs it
        configuration.sceneReconstruction = meshReconstruction(wanted: mesh)
        return configuration
    }

    /// World +Y is still up (east-up-south), so the floor fit and corridor hold. It has no
    /// mesh, which is why `SessionTracking.choose` keeps world tracking while doors are wanted.
    private func geoTrackingConfiguration() -> ARGeoTrackingConfiguration {
        let configuration = ARGeoTrackingConfiguration()
        configuration.planeDetection = []
        pinWideCamera(configuration, from: ARGeoTrackingConfiguration.supportedVideoFormats)
        if ARGeoTrackingConfiguration.supportsFrameSemantics(.sceneDepth) {
            configuration.frameSemantics.insert(.sceneDepth)
            if ARGeoTrackingConfiguration.supportsFrameSemantics(.smoothedSceneDepth) {
                configuration.frameSemantics.insert(.smoothedSceneDepth)
            }
        } else {
            log.notice("sceneDepth unsupported with geo-tracking; running without LiDAR depth")
        }
        return configuration
    }

    /// The back wide-angle camera's format, pinned so the preview never changes lens.
    /// ARKit's default is usually this camera already; pinning it makes that a guarantee,
    /// and the wide camera is the one LiDAR depth is registered to. Prefers ARKit's default
    /// format when it is on that camera, so resolution and frame rate stay the same.
    static func primaryVideoFormat(in formats: [ARConfiguration.VideoFormat]) -> ARConfiguration.VideoFormat? {
        let isWideBack = { (format: ARConfiguration.VideoFormat) in
            format.captureDeviceType == .builtInWideAngleCamera && format.captureDevicePosition == .back
        }
        if let first = formats.first, isWideBack(first) { return first }
        return formats.first(where: isWideBack)
    }

    private func pinWideCamera(_ configuration: ARConfiguration, from formats: [ARConfiguration.VideoFormat]) {
        guard let format = Self.primaryVideoFormat(in: formats) else { return }
        configuration.videoFormat = format
        log.debug("camera: back wide-angle, \(Int(format.imageResolution.width), privacy: .public)x\(Int(format.imageResolution.height), privacy: .public) at \(format.framesPerSecond, privacy: .public) fps")
    }

    /// Turns the classified mesh on or off without restarting tracking. While the session
    /// isn't running (stopped, or a call has the camera) it only records the wish, and the next
    /// `start()` applies it: re-running a paused session here and again in `start()` made the
    /// preview visibly jump.
    ///
    /// - Returns: true when tracking had to restart from scratch: the mesh was wanted while
    ///   geo-tracking, which can't build one, on a device that can, so the session went back
    ///   to world tracking.
    @MainActor
    @discardableResult
    func setMeshReconstruction(_ enabled: Bool) -> Bool {
        let changed = wantsMesh.withLock { wanted in
            defer { wanted = enabled }
            return wanted != enabled
        }
        guard cameraOwnership.callOwner == nil, changed,
              let running = runningTracking.withLock({ $0 })
        else { return false }
        if enabled, isMeshSupported, running == .geo {
            log.notice("mesh wanted while geo-tracking; switching to world tracking")
            // Geo-tracking was running, so world tracking is supported, and no call has the camera.
            runSession()
            return true
        }
        guard let configuration = session.configuration?.copy() as? ARWorldTrackingConfiguration else { return false }
        configuration.sceneReconstruction = meshReconstruction(wanted: enabled)
        // Re-running without .resetTracking keeps the world; dropping the mesh's anchors
        // stops stale doors from being found after it is switched off.
        session.run(configuration, options: enabled ? [] : [.removeExistingAnchors])
        return false
    }

    // MARK: - Geo-tracking (AR-2)

    /// False in the Simulator and on devices without an A12 or later chip and GPS.
    static var isGeoTrackingSupported: Bool { ARGeoTrackingConfiguration.isSupported }

    /// Asks for, or gives back, geo-tracking from the next `start()`. Calls nest like the
    /// analyzer's `start()`/`stop()`: the session geo-tracks while any `true` hasn't had its
    /// `false`. It doesn't restart a running session: that would reset the world CV has
    /// mapped. A call pauses the session and `endCallCameraOwnership` restarts it, so the
    /// choice carries over the call.
    @MainActor
    func setGeoTracking(_ wanted: Bool) {
        let balanced = geoTrackingRequests.withLock { requests in
            if wanted {
                requests += 1
                return true
            }
            guard requests > 0 else { return false }
            requests -= 1
            return true
        }
        if !balanced { log.fault("geo-tracking given back more often than it was asked for") }
    }

    /// What the running session uses; nil while stopped or a call has the camera.
    var tracking: SessionTracking? { runningTracking.withLock { $0 } }

    /// Records what the session runs now (nil: nothing), telling geo listeners when geo-tracking ends.
    private func setRunningTracking(_ tracking: SessionTracking?) {
        let previous = runningTracking.withLock { running in
            defer { running = tracking }
            return running
        }
        geoSession.withLock { geoSession in
            geoSession.begin(tracking, at: ProcessInfo.processInfo.systemUptime)
            guard SessionTracking.endsGeoTracking(from: previous, to: tracking) else { return }
            geoBroadcaster.send(GeoTrackingUpdate(state: .stopped, accuracy: .undetermined, timestamp: .now))
        }
    }

    /// Which session geo updates belong to; see `deliverGeoLocation`.
    var sessionGeneration: Int { geoSession.withLock { $0.generation } }

    /// Sends `update` unless the session it came from has since stopped, restarted or gone to a call.
    private func sendGeoUpdate(_ update: GeoTrackingUpdate, fromSession session: Int) {
        geoSession.withLock { current in
            guard current.generation == session else { return }
            geoBroadcaster.send(update)
        }
    }

    /// ARKit's answer to `getGeoLocation`, which lands later on a queue of its choosing, maybe
    /// after the session stopped or a call took the camera.
    func deliverGeoLocation(
        _ update: GeoTrackingUpdate,
        coordinate: CLLocationCoordinate2D,
        altitude: CLLocationDistance,
        error: (any Error)?,
        fromSession session: Int
    ) {
        if let error {
            log.error("getGeoLocation failed: \(error.localizedDescription, privacy: .public)")
            return
        }
        var located = update
        located.coordinate = GeoCoordinate(coordinate)
        located.altitude = altitude
        sendGeoUpdate(located, fromSession: session)
    }

    /// Asks whether geo-tracking is available where the phone is, and calls back once with the
    /// answer and any error.
    typealias GeoAvailabilityCheck = @Sendable (_ completion: @escaping @Sendable (Bool, (any Error)?) -> Void) -> Void

    /// The answer `refreshGeoAvailability()` found, while it is fresh; nil before then.
    var knownGeoAvailability: Bool? {
        geoAvailability.withLock { known in known.flatMap { $0.isFresh(at: now()) ? $0.isAvailable : nil } }
    }

    /// How long a check may go unanswered before a refresh gives up on it and asks again.
    static let geoAvailabilityTimeout: Duration = .seconds(30)

    /// Asks Apple in the background whether geo-tracking is available here, unless a fresh answer
    /// is kept or a check is running. Returns at once, since the camera never waits on it.
    func refreshGeoAvailability(check: @escaping GeoAvailabilityCheck = checkGeoAvailabilityWithARKit) {
        guard knownGeoAvailability == nil else { return }
        let clock = self.clock
        let isOverdue = Self.deadline(after: Self.geoAvailabilityTimeout, on: clock)
        let started = geoAvailabilityCheck.withLock { checks -> Int? in
            if let running = checks.running {
                guard running.isOverdue() else { return nil }
                Self.availabilityLog.notice("geo-tracking availability check timed out")
            }
            checks.started += 1
            checks.running = (checks.started, isOverdue)
            return checks.started
        }
        guard let started else { return }
        check { [weak self] available, error in
            self?.finishGeoAvailabilityCheck(started, available: available, error: error)
        }
    }

    /// Keeps check `id`'s answer, unless a refresh has given up on it. A failed check isn't a "no":
    /// it keeps nothing, so the next refresh asks again.
    private func finishGeoAvailabilityCheck(_ id: Int, available: Bool, error: (any Error)?) {
        geoAvailabilityCheck.withLock { checks in
            guard checks.running?.id == id else { return }
            checks.running = nil
            if let error {
                Self.availabilityLog.error("geo-tracking availability check failed: \(error.localizedDescription, privacy: .public)")
                return
            }
            geoAvailability.withLock { $0 = GeoAvailability(isAvailable: available, checkedAt: now()) }
            log.notice("geo-tracking available here: \(available, privacy: .public)")
        }
    }

    /// The availability checks started so far, and the one in flight.
    private struct GeoAvailabilityChecks {
        var started = 0
        /// nil while no check is in flight.
        var running: (id: Int, isOverdue: @Sendable () -> Bool)?
    }

    /// Whether `timeout` has passed on `clock` since this was called.
    private static func deadline<C: Clock<Duration>>(after timeout: Duration, on clock: C) -> @Sendable () -> Bool {
        let deadline = clock.now.advanced(by: timeout)
        return { clock.now >= deadline }
    }

    /// ARKit's check, where the device can geo-track at all.
    static func checkGeoAvailabilityWithARKit(_ completion: @escaping @Sendable (Bool, (any Error)?) -> Void) {
        guard isGeoTrackingSupported else { return completion(false, nil) }
        ARGeoTrackingConfiguration.checkAvailability(completionHandler: completion)
    }

    private static let availabilityLog = Logger(subsystem: "AccessAble", category: "ARSessionManager")

    /// Position and heading about once a second while geo-tracking, then `.stopped` when it ends.
    func geoTrackingUpdates() -> AsyncStream<GeoTrackingUpdate> {
        geoBroadcaster.stream(bufferingPolicy: .bufferingNewest(4))
    }

    /// Asks ARKit for the coordinate of a point in the session's world, calling back later.
    typealias GeoLocate = (
        _ point: SIMD3<Float>,
        _ completion: @escaping @Sendable (CLLocationCoordinate2D, CLLocationDistance, (any Error)?) -> Void
    ) -> Void

    /// Runs on the frame queue. Copies what it needs, so the frame isn't kept.
    private func publishGeoUpdate(from frame: ARFrame, in arSession: ARSession) {
        guard let status = frame.geoTrackingStatus else { return }
        let update = GeoTrackingUpdate(
            state: GeoTrackingUpdate.State(status.state),
            accuracy: GeoTrackingUpdate.Accuracy(status.accuracy),
            timestamp: GeoTrackingUpdate.date(ofFrameTimestamp: frame.timestamp),
            stateReason: GeoTrackingUpdate.StateReason(status.stateReason)
        )
        publishGeoUpdate(update, frameTimestamp: frame.timestamp, cameraTransform: frame.camera.transform) { point, completion in
            arSession.getGeoLocation(forPoint: point, completionHandler: completion)
        }
    }

    /// Sends `update`, from a frame captured at `frameTimestamp`, about once a second and only
    /// if the frame belongs to the current geo-tracking run. Once localized, `locate` finds its
    /// coordinate first. Takes no `ARFrame`, so it can be tested.
    func publishGeoUpdate(
        _ update: GeoTrackingUpdate,
        frameTimestamp: TimeInterval,
        cameraTransform transform: simd_float4x4,
        locate: GeoLocate
    ) {
        let session = geoSession.withLock { $0 }
        guard session.accepts(frameTimestamp: frameTimestamp) else { return }
        let due = lastGeoUpdate.withLock { last in
            guard frameTimestamp - last >= GeoTrackingUpdate.interval else { return false }
            last = frameTimestamp
            return true
        }
        guard due else { return }

        guard update.state == .localized else {
            sendGeoUpdate(update, fromSession: session.generation)
            return
        }
        var update = update
        update.heading = GeoTrackingUpdate.heading(cameraTransform: transform)
        let position = SIMD3(transform.columns.3.x, transform.columns.3.y, transform.columns.3.z)
        locate(position) { [weak self, update] coordinate, altitude, error in
            self?.deliverGeoLocation(
                update, coordinate: coordinate, altitude: altitude, error: error, fromSession: session.generation
            )
        }
    }

    private func meshReconstruction(wanted: Bool) -> ARConfiguration.SceneReconstruction {
        wanted && isMeshSupported ? .meshWithClassification : []
    }

    /// Pauses the session. Subscribers stay registered and get frames again after `start()`.
    @MainActor
    func stop() {
        cameraOwnership.requestARStop()
        cancelRecoveryTimeout()
        session.pause()
        setRunningTracking(nil)
        setStatus(.idle)
    }

    /// Pauses this exact shared session without changing the analyzer's client count.
    @MainActor
    func beginCallCameraOwnership() throws -> UUID {
        let token = try cameraOwnership.acquireForCall()
        pausedForCall.withLock { $0 = true }
        cancelRecoveryTimeout()
        session.pause()
        setRunningTracking(nil)
        setStatus(.lentToCall)
        return token
    }

    /// Call only after LiveKit has stopped its tracks. Restart only if AR still has clients.
    @MainActor
    func endCallCameraOwnership(_ token: UUID) throws {
        guard let shouldRestart = cameraOwnership.releaseFromCall(token) else { return }
        pausedForCall.withLock { $0 = false }
        if shouldRestart {
            do { try start() }
            catch {
                setStatus(.stopped(reason: error.localizedDescription))
                throw error
            }
        } else {
            setStatus(.idle)
        }
    }

    // MARK: - Subscribing to frames

    /// Calls `handler` on the frame queue with every new frame until the subscription is removed.
    @discardableResult
    func addFrameHandler(_ handler: @escaping FrameHandler) -> Subscription {
        let id = UUID()
        handlers.withLock { $0[id] = handler }
        return Subscription(id: id)
    }

    func removeFrameHandler(_ subscription: Subscription) {
        handlers.withLock { $0[subscription.id] = nil }
    }

    /// How many frame handlers are subscribed (tests).
    var frameHandlerCount: Int { handlers.withLock { $0.count } }

    // MARK: - Diagnostics

    /// Running totals for the T1 acceptance checks; `passes` becomes true once frames are
    /// flowing and the camera has moved. Shown on the Live detection screen.
    var healthReport: FrameHealthReport { health.withLock { $0.report } }

    /// ARKit's latest tracking state in words, e.g. "normal" or "limited: initializing".
    var trackingStateDescription: String { trackingState.withLock { $0 } }

    // MARK: - Guidance status (T27)

    /// Whether camera guidance is running right now. The session is the only thing that
    /// observes this, and it outlives every screen, so it is the one source of truth.
    var guidanceStatus: GuidanceStatus { status.withLock { $0 } }

    /// Status changes, starting with the current value so a screen that appears later is
    /// not left guessing. Only changes are sent; the same status twice is not republished.
    func guidanceStatuses() -> AsyncStream<GuidanceStatus> {
        statusBroadcaster.stream(bufferingPolicy: .bufferingNewest(4))
    }

    private func setStatus(_ newStatus: GuidanceStatus) {
        let changed = status.withLock { current in
            guard current != newStatus else { return false }
            current = newStatus
            return true
        }
        guard changed else { return }
        log.notice("guidance status: \(String(describing: newStatus), privacy: .public)")
        statusBroadcaster.send(newStatus)
    }

    /// ARKit relocalizes by itself once an interruption ends, and reports success by
    /// returning to normal tracking. Nothing reports failure, so waiting is the only way
    /// to notice that guidance is not coming back.
    private func scheduleRecoveryTimeout() {
        let task = Task { [weak self, clock] in
            try? await clock.sleep(for: Self.relocalizationTimeout)
            guard !Task.isCancelled, let self, case .recovering = self.guidanceStatus else { return }
            self.setStatus(.stopped(reason: "Tracking could not be recovered."))
        }
        let previous = recoveryTimeout.withLock { stored in
            defer { stored = task }
            return stored
        }
        previous?.cancel()
    }

    private func cancelRecoveryTimeout() {
        let previous = recoveryTimeout.withLock { stored in
            defer { stored = nil }
            return stored
        }
        previous?.cancel()
    }
}

// MARK: - ARSessionDelegate

extension ARSessionManager: ARSessionDelegate {
    func session(_ session: ARSession, didUpdate frame: ARFrame) {
        guard !pausedForCall.withLock({ $0 }) else { return }
        let image = frame.capturedImage
        health.withLock {
            $0.record(
                timestamp: frame.timestamp,
                imageSize: (CVPixelBufferGetWidth(image), CVPixelBufferGetHeight(image)),
                cameraTransform: frame.camera.transform
            )
        }

        // Copied out so no handler runs while the lock is held; a handler that
        // unsubscribes would otherwise deadlock.
        let current = handlers.withLock { Array($0.values) }
        for handler in current {
            handler(frame)
        }
        publishGeoUpdate(from: frame, in: session)
        // ARKit reports tracking-state *changes*; if tracking never left normal during an
        // interruption, no change comes and recovery would only end by timing out. A frame
        // with normal tracking is the same evidence.
        if case .normal = frame.camera.trackingState { trackingBecameNormal() }
    }

    func session(_ session: ARSession, cameraDidChangeTrackingState camera: ARCamera) {
        guard !pausedForCall.withLock({ $0 }) else { return }
        let description = switch camera.trackingState {
        case .normal: "normal"
        case .notAvailable: "not available"
        case .limited(.initializing): "limited: initializing"
        case .limited(.excessiveMotion): "limited: moving too fast"
        case .limited(.insufficientFeatures): "limited: not enough detail in view"
        case .limited(.relocalizing): "limited: relocalizing"
        case .limited: "limited"
        }
        trackingState.withLock { $0 = description }

        if case .normal = camera.trackingState { trackingBecameNormal() }
    }

    /// Normal tracking is the only signal ARKit gives that relocalization worked.
    func trackingBecameNormal() {
        switch guidanceStatus {
        case .interrupted, .recovering:
            cancelRecoveryTimeout()
            setStatus(.running)
        case .idle, .running, .lentToCall, .stopped, .unavailable:
            break
        }
    }

    func session(_ session: ARSession, didFailWithError error: Error) {
        guard !pausedForCall.withLock({ $0 }) else { return }
        log.error("ARKit session failed: \(error.localizedDescription, privacy: .public)")
        cancelRecoveryTimeout()
        setStatus(.stopped(reason: error.localizedDescription))
    }

    func sessionWasInterrupted(_ session: ARSession) {
        guard !pausedForCall.withLock({ $0 }) else { return }
        log.notice("ARKit session interrupted")
        cancelRecoveryTimeout()
        setStatus(.interrupted)
    }

    func sessionInterruptionEnded(_ session: ARSession) {
        guard !pausedForCall.withLock({ $0 }) else { return }
        log.notice("ARKit session interruption ended")
        // Not the same as "tracking works again": ARKit now has to recognize where it is,
        // and until it does, world coordinates mean nothing.
        setStatus(.recovering)
        scheduleRecoveryTimeout()
    }
}

enum ARSessionManagerError: LocalizedError {
    case worldTrackingUnsupported

    var errorDescription: String? {
        switch self {
        case .worldTrackingUnsupported:
            "This device does not support ARKit world tracking, so camera guidance is unavailable."
        }
    }
}

/// Whether camera guidance is actually running, for the screens that have to say so out
/// loud (T27).
///
/// One value rather than three loose callbacks: `sessionWasInterrupted`,
/// `sessionInterruptionEnded` and `didFailWithError` are transitions in a single lifecycle,
/// and reacting to each as it arrives produces contradictions — "guidance stopped" spoken
/// after the session already came back, because the speech was still queued behind
/// something else.
enum GuidanceStatus: Equatable, Sendable {
    /// Before `start()`, and after `stop()`.
    case idle
    /// The session is running; frames are flowing.
    case running
    /// Backgrounded, a phone call, or Siri. ARKit delivers nothing at all until it ends.
    case interrupted
    /// A video call has the camera (`beginCallCameraOwnership`); it comes back when the call
    /// ends. Not announced: the call is the user's own doing.
    case lentToCall
    /// The interruption ended and ARKit is relocalizing. The remembered floor and occupancy
    /// map are anchored in world coordinates, so they hold only if relocalization succeeds.
    case recovering
    /// Guidance has stopped and will not come back on its own.
    case stopped(reason: String)
    /// No ARKit world tracking on this device.
    case unavailable
}

extension GuidanceStatus {
    static let cameraOn = "Camera on."
    static let cameraOff = "Camera off."

    /// What to say on moving from `previous` into this status; nil when there is nothing
    /// worth saying. Just "Camera off." and "Camera on.":
    /// - off when a running camera is interrupted or fails;
    /// - on only once tracking works again (relocalized, or restarted after a stop), never
    ///   when ARKit merely hands the camera back.
    ///
    /// A call borrowing the camera (`.lentToCall`) and giving it back say nothing; failing to
    /// come back after it is a stop like any other, and says "Camera off."
    ///
    /// A stop while already off (relocalization timing out) says nothing: the user has heard
    /// "Camera off.", and `GuidanceRecovery` restarts it straight away, which ends in
    /// "Camera on." So an interruption is two words each way, not a failure message
    /// followed by a recovery one.
    func announcement(after previous: GuidanceStatus) -> AnnouncementEvent? {
        switch (previous, self) {
        case (.interrupted, .running), (.recovering, .running), (.stopped, .running):
            AnnouncementEvent(
                category: .system,
                priority: .high,
                text: Self.cameraOn,
                source: .system,
                dedupKey: "camera-on"
            )
        // Already off: said when the interruption began.
        case (.interrupted, .stopped), (.recovering, .stopped):
            nil
        case (.running, .interrupted), (_, .stopped):
            AnnouncementEvent(
                category: .system,
                priority: .high,
                text: Self.cameraOff,
                source: .system,
                dedupKey: "camera-off"
            )
        case (_, .unavailable):
            AnnouncementEvent(
                category: .system,
                priority: .critical,
                text: "Camera guidance is unavailable on this device.",
                source: .system,
                dedupKey: "guidance-unavailable"
            )
        default:
            nil
        }
    }

    /// Whether the display must be kept awake. Interrupted and recovering count: guidance is
    /// expected back within seconds, and letting the screen sleep in between would stop the
    /// camera for good.
    var keepsScreenAwake: Bool {
        switch self {
        case .running, .interrupted, .recovering, .lentToCall: true
        case .idle, .stopped, .unavailable: false
        }
    }
}
