import Synchronization

/// Resumes a continuation at most once; safe to call from Observation `onChange`.
final class OnceResume: @unchecked Sendable {
    private let done = Mutex(false)
    private let continuation: CheckedContinuation<Void, Never>

    init(_ continuation: CheckedContinuation<Void, Never>) {
        self.continuation = continuation
    }

    func resume() {
        let should = done.withLock { done -> Bool in
            if done { return false }
            done = true
            return true
        }
        if should { continuation.resume() }
    }
}
