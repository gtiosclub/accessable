import ARKit
import Foundation
import Synchronization
import UIKit
import os

/// Owner: Computer Vision (1.4). The live `SceneObservationProviding` service: subscribes to
/// the shared `ARSessionManager`, runs `ScenePerception` on its frames, publishes one
/// `SceneObservation` per analyzed frame and submits obstacle announcements to the shared
/// `AnnouncementSink`.
///
/// Frames go through a `LatestOnlyProcessor` (T3), so when analysis is slower than the
/// camera, stale frames are dropped rather than queued. `PerformanceMode` thins the input
/// further by only offering every Nth camera frame.
///
/// Every feature shares this one camera. `start()` and `stop()` nest: tracking starts with
/// the first `start()`, later ones join it without resetting the world, and the session
/// only pauses when every `start()` has had its `stop()`.
final class ARSceneAnalyzer: SceneObservationProviding, SceneDescribing, AskedImageProviding, SceneNavigating, GuidanceStatusProviding, GeoTrackingProviding, Sendable {
    let sessionManager: ARSessionManager
    let perception: ScenePerception
    /// Idle unless a field test is being recorded from the Live detection screen.
    let recorder = FieldTestRecorder()

    private let performance: any PerformanceModeProviding
    /// What the user wants an answer to include (T50).
    private let descriptionSettings: DescriptionSettings
    private let askAI: AskAI
    private let runtimeSettings: RuntimeSettings
    /// Plays the steering beep; nil where there is no audio (tests).
    private let steering: SteeringTones?
    private let broadcaster = Broadcaster<SceneObservation>(replaysLatest: true)
    private let processor: LatestOnlyProcessor<CapturedFrame>
    /// Returns whether tracking had to restart; see `ARSessionManager.setMeshReconstruction`.
    private let setMeshReconstruction: @MainActor @Sendable (Bool) -> Bool
    /// `ARSessionManager.start()`.
    private let startSession: @MainActor @Sendable () throws -> Void
    /// Calls the handler with each camera image; `ARSessionManager.addFrameHandler` (tests
    /// hand in images directly). Removed with `ARSessionManager.removeFrameHandler`.
    private let addImageHandler: @Sendable (@escaping @Sendable (CVPixelBuffer) -> Void) -> ARSessionManager.Subscription
    /// Copies Ask AI stills so encoding never holds ARKit's buffer.
    private let stillCopier = PixelBufferCopier()
    private let log = Logger(subsystem: "AccessAble", category: "ARSceneAnalyzer")
    /// Times the mesh debounce.
    private let clock: any Clock<Duration>
    /// Announcements go through a stream drained by one task, so they reach the sink in
    /// order without the analysis queue ever waiting on it.
    private let announcementQueue: AsyncStream<AnnouncementEvent>.Continuation

    private struct State {
        var frameCounter = 0
        var frameStride = PerformanceMode.normal.detectionFrameStride
        var interfaceOrientation: UIInterfaceOrientation = .portrait
        var subscription: ARSessionManager.Subscription?
        var modeTask: Task<Void, Never>?
        /// The still the latest Ask AI question was answered from.
        var lastAskedImage: Data?
        /// The active "take me to…" request, which needs the mesh in any mode.
        var navigationQuery: String?
        /// The pending mesh change, debounced so quick mode taps re-run the session once.
        var meshTask: Task<Void, Never>?
    }

    private let state = Mutex(State())
    /// How many callers of `start()` have not yet called `stop()`.
    @MainActor private var clientCount = 0

    /// An observation older than this means the camera isn't running.
    private static let observationFreshness: TimeInterval = 1
    /// How long "Describe my surroundings" waits for a first frame when the camera was off.
    private static let wakeTimeout: Duration = .seconds(4)

    init(
        sessionManager: ARSessionManager,
        perception: ScenePerception = ScenePerception(),
        performance: any PerformanceModeProviding,
        announcements: any AnnouncementSink,
        askAI: AskAI = AskAI(),
        runtimeSettings: RuntimeSettings = RuntimeSettings(),
        steering: SteeringTones? = nil,
        descriptionSettings: DescriptionSettings = DescriptionSettings(),
        setMeshReconstruction: (@MainActor @Sendable (Bool) -> Bool)? = nil,
        startSession: (@MainActor @Sendable () throws -> Void)? = nil,
        addImageHandler: (@Sendable (@escaping @Sendable (CVPixelBuffer) -> Void) -> ARSessionManager.Subscription)? = nil,
        clock: any Clock<Duration> = ContinuousClock()
    ) {
        self.sessionManager = sessionManager
        self.setMeshReconstruction = setMeshReconstruction ?? { sessionManager.setMeshReconstruction($0) }
        self.startSession = startSession ?? { try sessionManager.start() }
        self.addImageHandler = addImageHandler ?? { handler in
            sessionManager.addFrameHandler { handler($0.capturedImage) }
        }
        self.clock = clock
        self.perception = perception
        self.performance = performance
        self.askAI = askAI
        self.runtimeSettings = runtimeSettings
        self.steering = steering
        self.descriptionSettings = descriptionSettings

        let (pending, announcementQueue) = AsyncStream.makeStream(
            of: AnnouncementEvent.self, bufferingPolicy: .bufferingNewest(16)
        )
        self.announcementQueue = announcementQueue
        // Ends when the analyzer, and with it the continuation, goes away.
        Task {
            for await event in pending {
                await announcements.submit(event)
            }
        }

        processor = LatestOnlyProcessor(label: "AccessAble.ARSceneAnalyzer.analysis") {
            [perception, broadcaster, announcementQueue, recorder, sessionManager, steering] captured in
            guard !sessionManager.isPausedForCall else { return }
            let analysis = perception.analyze(captured.frame, interfaceOrientation: captured.interfaceOrientation)
            // A frame already in flight when the call began must not publish stale warnings.
            guard !sessionManager.isPausedForCall else { return }
            broadcaster.send(analysis.observation)
            if let steering {
                let cue = perception.diagnostics.steering
                Task { @MainActor in
                    guard !sessionManager.isPausedForCall else { return }
                    steering.update(cue)
                }
            }
            // Register emitted event IDs before delivery starts. A delivered warning can arrive
            // after its field-test scenario closes, and the recorder must retain its origin.
            recorder.record(FieldTestRecorder.FrameRecord(
                analysis: analysis,
                diagnostics: perception.diagnostics,
                frameTimestamp: captured.frame.timestamp,
                now: ProcessInfo.processInfo.systemUptime,
                tracking: sessionManager.trackingStateDescription,
                cameraFPS: sessionManager.healthReport.averageFPS
            ))
            for event in analysis.announcements {
                announcementQueue.yield(event)
            }
        }
        // "Camera off." / "Camera on." come from `GuidanceStatus.announcement(after:)`, said by
        // `GuidanceRecovery` for the trip and the camera screen, so the camera is called on
        // only once tracking actually works again.
    }

    // MARK: - SceneObservationProviding

    func observations() -> AsyncStream<SceneObservation> {
        broadcaster.stream()
    }

    func start() async throws {
        try await acquireCamera()
    }

    func stop() async {
        await releaseCamera()
    }

    @MainActor
    private func acquireCamera() throws {
        guard clientCount == 0 else {
            clientCount += 1
            return
        }
        // A new session starts with no "take me to…" request; the mode decides the mesh.
        state.withLock { $0.navigationQuery = nil }
        // the session isn't running yet, so this never restarts it
        _ = setMeshReconstruction(perception.mode.usesMesh)
        try startSession()
        clientCount = 1
        // Tracking restarts from scratch, so nothing remembered about the old world holds.
        perception.reset()

        let subscription = sessionManager.addFrameHandler { [weak self] frame in
            self?.receive(frame)
        }
        // Adapt the frame stride to the global performance mode (owned by 3.3).
        let modeTask = Task { [weak self, performance] in
            for await mode in performance.modes() {
                self?.state.withLock { $0.frameStride = max(1, mode.detectionFrameStride) }
            }
        }
        let previous = state.withLock { state in
            defer {
                state.subscription = subscription
                state.modeTask = modeTask
            }
            return (state.subscription, state.modeTask)
        }
        if let subscription = previous.0 { sessionManager.removeFrameHandler(subscription) }
        previous.1?.cancel()
    }

    @MainActor
    private func releaseCamera() {
        guard clientCount > 0 else { return }
        clientCount -= 1
        guard clientCount == 0 else { return }
        let (subscription, modeTask, meshTask) = state.withLock { state in
            defer {
                state.subscription = nil
                state.modeTask = nil
                state.meshTask = nil
            }
            return (state.subscription, state.modeTask, state.meshTask)
        }
        if let subscription { sessionManager.removeFrameHandler(subscription) }
        modeTask?.cancel()
        // nothing runs on the stopped session; the next start() applies the mode as it is then
        meshTask?.cancel()
        processor.cancelPending()
        sessionManager.stop()
        steering?.update(nil)
    }

    // MARK: - GuidanceStatusProviding

    /// Call ownership does not add/remove any of the scene/trip clients' camera holds.
    @MainActor
    func pauseForCall() throws -> UUID {
        let token = try sessionManager.beginCallCameraOwnership()
        processor.cancelPending()
        steering?.update(nil)
        return token
    }

    @MainActor
    func resumeAfterCall(_ token: UUID) throws {
        resetPerceptionKeepingNavigation()
        try sessionManager.endCallCameraOwnership(token)
    }

    var guidanceStatus: GuidanceStatus { sessionManager.guidanceStatus }

    func guidanceStatuses() -> AsyncStream<GuidanceStatus> { sessionManager.guidanceStatuses() }

    /// A session that could not relocalize comes back as a different world, so tracking is
    /// re-run from scratch and the remembered floor and occupancy map, anchored in
    /// coordinates that no longer mean anything, are cleared; an active "take me to…" request
    /// is kept. It doesn't go through `start()`: that would add a camera hold nobody releases.
    func restartGuidance() async throws {
        try await restartTracking()
    }

    @MainActor
    private func restartTracking() throws {
        guard clientCount > 0 else { return }
        try startSession()
        resetPerceptionKeepingNavigation()
    }

    /// Forgets the old world after tracking restarted, but not the "take me to…" request: the
    /// user still wants it. The latest one is put back, so a request made meanwhile isn't undone.
    @MainActor
    private func resetPerceptionKeepingNavigation() {
        perception.reset()
        if let query = state.withLock({ $0.navigationQuery }) { perception.navigate(to: query) }
    }

    /// Tells the analyzer how the device is held, so Vision gets the right image
    /// orientation and boxes come back upright.
    func setInterfaceOrientation(_ orientation: UIInterfaceOrientation) {
        state.withLock { $0.interfaceOrientation = orientation }
    }

    // MARK: - SceneDescribing

    /// Tier A: built from the latest observation, offline (T18). Instant while the camera is
    /// running; otherwise the camera is woken for one analyzed frame, so the answer works
    /// from Home and never describes a room the user has left.
    func describeCurrentScene() async -> String {
        SceneDescriptionBuilder(profile: descriptionSettings.profile).describe(
            await currentObservation(),
            usesMetricUnits: runtimeSettings.usesMetricUnits
        )
    }

    private func currentObservation() async -> SceneObservation {
        if let latest = broadcaster.latest,
           Date.now.timeIntervalSince(latest.timestamp) < Self.observationFreshness {
            return latest
        }
        let requested = Date.now
        // Subscribed first, so the frame can't slip past. It may replay an old observation.
        let observations = broadcaster.stream()
        do {
            try await start()
        } catch {
            return .empty
        }
        let observation = await withTaskGroup(of: SceneObservation?.self) { group in
            group.addTask {
                for await observation in observations where observation.timestamp >= requested {
                    return observation
                }
                return nil
            }
            group.addTask {
                try? await Task.sleep(for: Self.wakeTimeout)
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
        await stop()
        return observation ?? .empty
    }

    /// Tier B, "Ask AI" (T19): the next camera frame as a still, plus what the pipeline
    /// last saw (the objects, distances and directions "Describe my surroundings" uses),
    /// answered on the device. Runs beside the obstacle pipeline, never in it.
    /// `locationContext` is not used yet. Asked with no camera running (by voice from Home,
    /// T38), the camera is woken for the question, as Describe does.
    func ask(_ question: String, locationContext: String?) async throws -> String {
        try await ask(question, conversation: [])
    }

    /// Ask AI with the conversation so far, for follow-ups (the camera screen's Describe mode).
    func ask(_ question: String, conversation: [AskAITurn]) async throws -> String {
        state.withLock { $0.lastAskedImage = nil }
        let imageData: Data
        let observation: SceneObservation?
        if let latest = broadcaster.latest, Date.now.timeIntervalSince(latest.timestamp) < Self.observationFreshness {
            imageData = try await captureStillImage()
            observation = latest
        } else {
            try await start()
            do {
                let woken = await currentObservation()
                imageData = try await captureStillImage()
                observation = woken
            } catch {
                await stop()
                throw error
            }
            await stop()
        }
        state.withLock { $0.lastAskedImage = imageData }
        return try await askAI.answer(
            question, imageData: imageData, observation: observation ?? .empty, conversation: conversation
        ).answer
    }

    /// The next frame from the shared session as an upright JPEG. Frames only flow while
    /// the session runs, so this gives up after `timeout` rather than waiting forever.
    @concurrent
    func captureStillImage(timeout: Duration = .seconds(1)) async throws -> Data {
        let orientation = CGImagePropertyOrientation(cameraImageIn: state.withLock { $0.interfaceOrientation })
        guard let image = await nextCameraImage(timeout: timeout) else { throw AskAIError.noCameraImage }
        return try stillImageJPEG(from: image.pixelBuffer, orientation: orientation)
    }

    /// A copy of the next camera image, or nil after `timeout`. The frame handler is removed
    /// before this returns, so nothing is copied while the still is encoded.
    @concurrent
    func nextCameraImage(timeout: Duration) async -> CapturedImage? {
        let (frames, continuation) = AsyncStream.makeStream(of: CapturedImage.self, bufferingPolicy: .bufferingNewest(1))
        // Copies on the frame queue, so ARKit gets its buffer back as soon as the handler returns.
        let subscription = addImageHandler { [stillCopier, log] image in
            do {
                continuation.yield(CapturedImage(pixelBuffer: try stillCopier.copy(image)))
            } catch {
                log.error("still skipped: could not copy camera buffer: \(String(describing: error), privacy: .public)")
            }
        }
        let timeoutTask = Task {
            try? await Task.sleep(for: timeout)
            continuation.finish()
        }
        defer {
            sessionManager.removeFrameHandler(subscription)
            continuation.finish()
            timeoutTask.cancel()
        }

        for await image in frames {
            return image
        }
        return nil
    }

    // MARK: - AskedImageProviding

    var lastAskedImage: Data? { state.withLock { $0.lastAskedImage } }

    // MARK: - SceneNavigating

    func navigate(to query: String?) {
        state.withLock { $0.navigationQuery = query }
        perception.navigate(to: query)
        updateMesh()
    }

    /// Switches what the pipeline runs and speaks (Walk, Find, Read, Describe).
    func setMode(_ mode: LiveMode) {
        perception.setMode(mode)
        updateMesh()
    }

    /// Doors come from the mesh, which is only built in Find or during a "take me to…".
    /// Turning the mesh on or off re-runs the session, which makes the preview hitch, and while
    /// geo-tracking turning it on restarts tracking from scratch. So the change waits a moment
    /// and only the latest one is applied: tapping through Find to another mode does nothing.
    /// Starting or ending a "take me to…" waits the same moment.
    private func updateMesh() {
        let task = Task { @MainActor [weak self, clock] in
            try? await clock.sleep(for: Self.meshDebounce)
            guard !Task.isCancelled, let self else { return }
            let wanted = perception.mode.usesMesh || state.withLock { $0.navigationQuery != nil }
            // leaving geo-tracking for the mesh restarts the world
            guard setMeshReconstruction(wanted) else { return }
            resetPerceptionKeepingNavigation()
        }
        let previous = state.withLock { state in
            defer { state.meshTask = task }
            return state.meshTask
        }
        previous?.cancel()
    }

    private static let meshDebounce: Duration = .milliseconds(300)

    // MARK: - GeoTrackingProviding (AR-2)

    func prepareGeoTracking() async {
        sessionManager.refreshGeoAvailability()
    }

    func knownGeoAvailability() async -> Bool? {
        sessionManager.knownGeoAvailability
    }

    func setGeoTrackingWanted(_ wanted: Bool) async {
        await MainActor.run { sessionManager.setGeoTracking(wanted) }
    }

    func geoTrackingUpdates() -> AsyncStream<GeoTrackingUpdate> {
        sessionManager.geoTrackingUpdates()
    }

    var navigationStatus: NavigationStatus? { perception.navigationStatus }

    // MARK: - Frames

    private func receive(_ frame: ARFrame) {
        guard !sessionManager.isPausedForCall else { return }
        let orientation = state.withLock { state -> UIInterfaceOrientation? in
            state.frameCounter += 1
            return state.frameCounter % state.frameStride == 0 ? state.interfaceOrientation : nil
        }
        guard let orientation else { return }
        processor.submit(CapturedFrame(frame: frame, interfaceOrientation: orientation))
    }
}

/// Carries an `ARFrame` from the session's queue to the analysis queue.
///
/// `@unchecked Sendable` because `ARFrame` is not `Sendable`. It is safe because ARKit never
/// mutates a delivered frame and, once submitted, the frame is only read on the analysis queue.
private struct CapturedFrame: @unchecked Sendable {
    let frame: ARFrame
    let interfaceOrientation: UIInterfaceOrientation
}

/// Carries a copy of one camera image from the session's queue to an Ask AI question.
///
/// `@unchecked Sendable` because `CVPixelBuffer` is not `Sendable`. It is safe because the
/// buffer is our copy, nothing writes to it after it is yielded, and Ask AI only reads it,
/// once, to encode the still.
struct CapturedImage: @unchecked Sendable {
    let pixelBuffer: CVPixelBuffer
}

/// Lets the UI show which camera image an Ask AI answer came from. Separate from
/// `SceneDescribing` so that contract stays as it is; services without a camera don't conform.
protocol AskedImageProviding: Sendable {
    /// The JPEG of the latest question's still; nil before any question, or if capture failed.
    var lastAskedImage: Data? { get }
}

/// Lets a screen hear when camera guidance stops or comes back, so it can say so and keep
/// the display awake while guidance runs (T27). Separate from `SceneObservationProviding`
/// so that contract stays as it is; services without a camera don't conform.
protocol GuidanceStatusProviding: Sendable {
    var guidanceStatus: GuidanceStatus { get }
    func guidanceStatuses() -> AsyncStream<GuidanceStatus>
    /// Restarts guidance from scratch, discarding everything remembered about the old world.
    func restartGuidance() async throws
}

/// "Take me to the chair": scan the room by turning on the spot, then be steered to it.
/// Separate from `SceneObservationProviding` so that contract stays as it is.
protocol SceneNavigating: Sendable {
    /// Starts a request, replacing any current one; nil cancels.
    func navigate(to query: String?)
    /// Progress of the current request, refreshed with every analyzed frame.
    var navigationStatus: NavigationStatus? { get }
}
