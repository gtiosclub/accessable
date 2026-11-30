import CoreNFC
import Foundation
import Synchronization
import os

private let log = Logger(subsystem: "AccessAble", category: "NFC")

/// Reads NFC stickers through the system's scan sheet.
/// Owner: User Interaction (3.3).
///
/// One press opens a window rather than a single read: the session keeps polling, so the user
/// can tap several plaques down a corridor and hear each one. iOS closes the sheet itself after
/// about a minute, which is why the window cannot simply be left open.
///
/// Thin on purpose. It hands back each tag's raw URI and nothing else — what a tag *means* is
/// `TagPayload`'s job, which is a pure value type the headless test harness can reach. CoreNFC
/// exists only on a device, so everything worth testing is deliberately on the other side of
/// this boundary.
///
/// `@unchecked Sendable` because `NFCNDEFReaderSession` is not `Sendable`. It is safe because
/// both pieces of mutable state are touched only inside `state`'s lock, which is also what
/// enforces one window at a time, and the session object never crosses that boundary.
final class NFCTagReader: NSObject, TagScanning, @unchecked Sendable {
    /// False in the Simulator, where CoreNFC does not exist, and on hardware with no reader.
    /// True on a device whose entitlement is missing, which shows up when a session begins.
    static var isSupported: Bool { NFCNDEFReaderSession.readingAvailable }

    /// Read aloud by the system sheet, so it says where the antenna is rather than just "ready".
    static let prompt = "Hold the top of your phone against the tag."
    /// Shown after each read, so the sheet says the window is still open.
    static let continuePrompt = "Tag read. Hold against another tag, or close to finish."
    /// A breath before polling resumes, giving the user time to lift the phone off the tag they
    /// just read.
    static let repollDelay: Duration = .seconds(1)
    /// The same tag again within this long is the phone still resting on it, not the user asking
    /// twice. A deliberate second tap means lifting the phone and bringing it back, which takes
    /// longer than this.
    static let sameTagWindow: TimeInterval = 2

    /// Everything about one open window. All `Sendable`, so it lives in the `Mutex`; the session
    /// object itself cannot and is held beside it.
    private struct Window {
        let continuation: AsyncThrowingStream<String, any Error>.Continuation
        var lastURI: String?
        var lastReadAt: Date?
    }

    private let state = Mutex<Window?>(nil)
    /// Kept alive for the length of one window, because a session that is deallocated mid-read
    /// never calls back. Read and written only inside `state`'s lock.
    private nonisolated(unsafe) var activeSession: NFCNDEFReaderSession?

    func scans() -> AsyncThrowingStream<String, any Error> {
        AsyncThrowingStream { continuation in
            guard Self.isSupported else {
                continuation.finish(throwing: NFCTagReaderError.unsupported)
                return
            }
            // invalidateAfterFirstRead: false is what keeps the window open past the first tag.
            let reader = NFCNDEFReaderSession(delegate: self, queue: nil, invalidateAfterFirstRead: false)
            reader.alertMessage = Self.prompt
            let isBusy = state.withLock { current in
                guard current == nil else { return true }
                current = Window(continuation: continuation)
                activeSession = reader
                return false
            }
            guard !isBusy else {
                continuation.finish(throwing: NFCTagReaderError.busy)
                return
            }
            // If the caller stops listening — screen dismissed, task cancelled — close the
            // sheet rather than leave the reader running behind it.
            continuation.onTermination = { [weak self] _ in self?.close() }
            reader.begin()
        }
    }

    /// Ends the window once, telling whoever is listening why. `error` nil is a clean close.
    private func end(throwing error: (any Error)?) {
        let continuation = state.withLock { current -> AsyncThrowingStream<String, any Error>.Continuation? in
            guard let window = current else { return nil }
            current = nil
            activeSession = nil
            return window.continuation
        }
        // Outside the lock: finishing runs `onTermination`, which takes it again.
        continuation?.finish(throwing: error)
    }

    /// Tears down the hardware session without touching the stream, for when the stream is what
    /// ended. Does nothing if the window is already closed.
    private func close() {
        state.withLock { current in
            current = nil
            activeSession?.invalidate()
            activeSession = nil
        }
    }

    /// Resumes polling a moment after a read, so the window keeps taking tags.
    private func scheduleRepoll() {
        Task { [weak self] in
            try? await Task.sleep(for: Self.repollDelay)
            guard let self else { return }
            state.withLock { current in
                guard current != nil else { return }
                activeSession?.restartPolling()
            }
        }
    }

    /// The first record that reads as one of our tags, else the first readable record at all so
    /// the caller can say "that isn't an AccessAble tag" rather than nothing.
    ///
    /// This is the one place the reader looks at content, and only to choose between records on
    /// a multi-record tag — it still never decides what the tag means.
    private static func uri(in messages: [NFCNDEFMessage]) -> String? {
        let candidates = messages.flatMap(\.records).compactMap { record -> String? in
            if let url = record.wellKnownTypeURIPayload() { return url.absoluteString }
            // Some tag writers store a plain text record instead of a URI record.
            let (text, _) = record.wellKnownTypeTextPayload()
            return text?.isEmpty == false ? text : nil
        }
        return candidates.first { TagPayload.decode($0) != nil } ?? candidates.first
    }
}

extension NFCTagReader: NFCNDEFReaderSessionDelegate {
    func readerSessionDidBecomeActive(_ session: NFCNDEFReaderSession) {
        log.info("NFC scan window open")
    }

    func readerSession(_ session: NFCNDEFReaderSession, didDetectNDEFs messages: [NFCNDEFMessage]) {
        defer {
            session.alertMessage = Self.continuePrompt
            scheduleRepoll()
        }
        guard let uri = Self.uri(in: messages) else {
            // Nothing usable on it, but the window stays open for the next tag.
            log.notice("Tag read with no URI or text record")
            return
        }
        let continuation = state.withLock { current -> AsyncThrowingStream<String, any Error>.Continuation? in
            guard var window = current else { return nil }
            let now = Date()
            if window.lastURI == uri,
               now.timeIntervalSince(window.lastReadAt ?? .distantPast) < Self.sameTagWindow {
                // A sliding window: a phone resting on a sticker is re-read about every second
                // (restartPolling), and must not be told the same place every other read.
                window.lastReadAt = now
                current = window
                return nil
            }
            window.lastURI = uri
            window.lastReadAt = now
            current = window
            return window.continuation
        }
        continuation?.yield(uri)
    }

    func readerSession(_ session: NFCNDEFReaderSession, didInvalidateWithError error: any Error) {
        switch (error as? NFCReaderError)?.code {
        case .readerSessionInvalidationErrorUserCanceled, .readerSessionInvalidationErrorFirstNDEFTagRead:
            // Closing the sheet is a decision, not a failure. Say nothing about it.
            end(throwing: nil)
        case .readerSessionInvalidationErrorSessionTimeout:
            // Worth saying: the sheet closing is invisible, and further taps would do nothing.
            end(throwing: NFCTagReaderError.timedOut)
        default:
            log.error("NFC session invalidated: \(error.localizedDescription, privacy: .public)")
            end(throwing: NFCTagReaderError.failed)
        }
    }
}

/// Why a scan window ended early. The messages are the app's own words: a tag never chooses
/// them, and neither does a system error, whose text is logged rather than spoken.
enum NFCTagReaderError: LocalizedError, Equatable {
    /// No reader on this device, or running in the Simulator.
    case unsupported
    /// A scan window is already open.
    case busy
    /// iOS closed the sheet after its own time limit.
    case timedOut
    /// The session ended for any other reason, including a missing entitlement.
    case failed

    var errorDescription: String? {
        switch self {
        case .unsupported: "This iPhone can't scan tags."
        case .busy: "A scan is already running."
        case .timedOut: "Tag scanning stopped."
        case .failed: "The scan didn't finish."
        }
    }
}
