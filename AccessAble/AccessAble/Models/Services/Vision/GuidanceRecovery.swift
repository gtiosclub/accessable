import Foundation
import OSLog
import Synchronization

/// Says "Camera off." and "Camera on." as camera guidance stops and comes back, and asks for
/// one restart when a session cannot recover on its own (T27), for as long as anyone holds it.
///
/// One per app (`AppServices.guidanceRecovery`), shared by the trip and the camera screen: both
/// hold the one `ARSession`, and two watchers would restart it twice and say everything twice.
///
/// A camera that drops out and is back within `offGrace` says nothing either way: ARKit loses
/// the camera for a moment when the phone runs hot or the system wants it, and "Camera off.
/// Camera on." every few seconds told the user nothing they could act on.
final class GuidanceRecovery: Sendable {
    private struct State {
        var holders = 0
        var task: Task<Void, Never>?
    }

    private let state = Mutex(State())
    private let offGrace: Duration

    /// - Parameter offGrace: How long the camera must stay off before "Camera off." is said; `.zero` says it at once.
    init(offGrace: Duration = .seconds(2)) {
        self.offGrace = offGrace
    }

    /// Starts watching `provider` for the first holder; later holders join that watch.
    /// Each call needs one `release()`.
    func hold(_ provider: any GuidanceStatusProviding, announcements: any AnnouncementSink) {
        state.withLock { state in
            state.holders += 1
            guard state.holders == 1 else { return }
            state.task = Task { [offGrace] in await Self.watch(provider, announcements: announcements, offGrace: offGrace) }
        }
    }

    /// Stops watching once the last holder lets go.
    func release() {
        let task = state.withLock { state -> Task<Void, Never>? in
            guard state.holders > 0 else { return nil }
            state.holders -= 1
            guard state.holders == 0 else { return nil }
            defer { state.task = nil }
            return state.task
        }
        task?.cancel()
    }

    private static let log = Logger(subsystem: "AccessAble", category: "GuidanceRecovery")

    private static func watch(
        _ provider: any GuidanceStatusProviding, announcements: any AnnouncementSink, offGrace: Duration
    ) async {
        var status = provider.guidanceStatus
        /// "Camera off." waiting out the grace; whether it has been said.
        var pendingOff: Task<Void, Never>?
        let saidOff = Flag()
        defer { pendingOff?.cancel() }
        /// Off already when the watch began: the user may have heard so then, so coming on is news.
        var offFromStart = switch status {
        case .stopped, .interrupted, .recovering: true
        case .idle, .running, .lentToCall, .unavailable: false
        }
        /// One automatic restart per failure. A session that fails again straight away is a
        /// device or permission problem, and retrying it in a loop only delays telling the user.
        var hasRetried = false
        for await next in provider.guidanceStatuses() {
            guard !Task.isCancelled else { return }
            let previous = status
            guard next != previous else { continue }
            status = next

            if let event = next.announcement(after: previous) {
                switch event.text {
                case GuidanceStatus.cameraOff where offGrace > .zero:
                    pendingOff?.cancel()
                    pendingOff = Task {
                        do { try await Task.sleep(for: offGrace) } catch { return }
                        saidOff.value.withLock { $0 = true }
                        await announcements.submit(event)
                    }
                case GuidanceStatus.cameraOn where offGrace > .zero:
                    // Back within the grace: nothing was said, so nothing to take back.
                    pendingOff?.cancel()
                    pendingOff = nil
                    let wasSaid = saidOff.value.withLock { said in defer { said = false }; return said }
                    if wasSaid || offFromStart { await announcements.submit(event) }
                default:
                    await announcements.submit(event)
                }
            }
            if case .running = next { hasRetried = false; offFromStart = false }
            guard case .stopped = next, !hasRetried, !Task.isCancelled else { continue }
            hasRetried = true
            do {
                try await provider.restartGuidance()
            } catch {
                // A stop from running has just said "Camera off."; one after an interruption
                // said it when the interruption began. Either way the user knows; this only
                // records that it is staying off.
                log.error("guidance restart failed: \(error.localizedDescription, privacy: .public)")
            }
        }
    }
}

/// Whether "Camera off." has been said, shared with the task that says it after the grace.
private final class Flag: Sendable {
    let value = Mutex(false)
}
