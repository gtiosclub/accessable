import AVFoundation
import UIKit
 
@MainActor
final class SpeechOutput: NSObject {
    private var synthesizer = AVSpeechSynthesizer()
    private var isInCall = false

    /// LiveKit owns the shared audio session until disconnect finishes.
    func setInCall(_ inCall: Bool) { isInCall = inCall }
    /// Resumed with false when the utterance got stuck.
    private var waiting: [ObjectIdentifier: CheckedContinuation<Bool, Never>] = [:]
    /// When the synthesizer last started a word.
    private var lastWordAt: ContinuousClock.Instant?
    /// Silence in the middle of an utterance this long means the system stopped it without saying so.
    private static let stallLimit: Duration = .seconds(4)
    private var voiceOverWaiter: (text: String, continuation: CheckedContinuation<Void, Never>)?
    /// Set once in init and read in deinit, which can run on any thread.
    private nonisolated(unsafe) var announcementObserver: NSObjectProtocol?
    /// The best voice installed for the user's language: Premium or Enhanced when they have
    /// downloaded one (Settings → Accessibility → Spoken Content → Voices), far clearer than
    /// the compact default. Listing voices takes a moment, so it is looked up off the main
    /// thread; until then the default voice speaks.
    private var voice: AVSpeechSynthesisVoice?
 
    override init() {
        super.init()
        synthesizer.delegate = self
        synthesizer.usesApplicationAudioSession = true
        Task { [weak self] in
            let best = await Task.detached(priority: .utility) { Self.bestVoice() }.value
            self?.voice = best
        }
        announcementObserver = NotificationCenter.default.addObserver(
            forName: UIAccessibility.announcementDidFinishNotification, object: nil, queue: .main
        ) { [weak self] note in
            let text = note.userInfo?[UIAccessibility.announcementStringValueUserInfoKey] as? String
            MainActor.assumeIsolated { self?.voiceOverFinished(text) }
        }
    }
 
    // Not `isolated`: the engine's own drain task can hold the last reference, so this can run on a
    // background thread, and an isolated deinit on an NSObject subclass traps there instead of hopping.
    deinit {
        if let announcementObserver { NotificationCenter.default.removeObserver(announcementObserver) }
    }
 
    // Speaks text and returns when finished, interrupted, or stop()
    // Never cuts off what is already being said. isImportant: VoiceOver can't talk over it
    func speak(_ text: String, rate: Float, isImportant: Bool, volume: Float = 1) async {
        // The voice agent stops listening while the app talks, so it doesn't hear itself.
        AudioSessionCoordinator.shared.speechStarted()
        defer {
            AudioSessionCoordinator.shared.speechEnded()
            if waiting.isEmpty, !isInCall { AudioSessionCoordinator.shared.deactivateAfterPlayback() }
        }
        if UIAccessibility.isVoiceOverRunning, UIApplication.shared.applicationState == .active {
            await announceWithVoiceOver(text, isImportant: isImportant)
        } else {
            await speakWithSynthesizer(text, rate: rate, volume: volume)
        }
    }
 
    // Workaround because VoiceOver announcements can't be cancelled
    func stop() {
        synthesizer.stopSpeaking(at: .immediate)
        // the system doesn't always report a cancelled utterance
        for id in waiting.keys { utteranceEnded(id) }
        voiceOverFinished(voiceOverWaiter?.text)
    }
 
    // AVSpeechSynthesizer stuff
    
    /// An utterance that gets stuck is tried once more, then given up, so it never holds up what comes after it.
    private func speakWithSynthesizer(_ text: String, rate: Float, volume: Float) async {
        for _ in 0..<2 {
            if await utter(text, rate: rate, volume: volume) { return }
            // a stuck synthesizer can stay stuck
            synthesizer.delegate = nil
            synthesizer.stopSpeaking(at: .immediate)
            synthesizer = AVSpeechSynthesizer()
            synthesizer.delegate = self
            synthesizer.usesApplicationAudioSession = true
        }
    }

    /// Returns false when the utterance got stuck.
    private func utter(_ text: String, rate: Float, volume: Float) async -> Bool {
        // Outside calls, restore playback after dictation (which switches the shared session to
        // .record and would make speech silent). During calls, LiveKit owns the session.
        if !isInCall {
            AudioSessionCoordinator.shared.activateForPlayback()
        }
        let utterance = AVSpeechUtterance(string: text)
        utterance.volume = min(max(volume, 0), 1)
        utterance.voice = voice
        utterance.rate = rate // GuidanceProfile.speechRate is already in AVSpeechUtterance units
        let id = ObjectIdentifier(utterance)
        lastWordAt = nil
        let watchdog = Task { [weak self] in
            let started = ContinuousClock.now
            // for voices that don't report their words: well over what the slowest rate takes
            let limit = Duration.seconds(5 + Double(text.count) / (rate < 0.4 ? 3 : 7))
            while (try? await Task.sleep(for: .milliseconds(500))) != nil {
                guard let self, self.waiting[id] != nil else { return }
                let isStuck = if let word = self.lastWordAt {
                    ContinuousClock.now - word > Self.stallLimit
                } else {
                    ContinuousClock.now - started > limit
                }
                if isStuck { self.waiting.removeValue(forKey: id)?.resume(returning: false) }
            }
        }
        defer {
            watchdog.cancel()
            // keeps the utterance alive, so its identifier isn't reused while it is waited for
            withExtendedLifetime(utterance) {}
        }
        return await withCheckedContinuation { continuation in
            waiting[ObjectIdentifier(utterance)] = continuation
            synthesizer.speak(utterance)
        }
    }
 
    /// Highest quality for the current language, else for any variant of it ("en-GB" when
    /// only British English is installed), else the system default.
    nonisolated private static func bestVoice() -> AVSpeechSynthesisVoice? {
        let language = AVSpeechSynthesisVoice.currentLanguageCode()
        let base = language.split(separator: "-").first.map(String.init) ?? language
        // Novelty voices ("Bells", "Albert") are default quality; skip them, and only pick a
        // voice ourselves when it is better than the system's default.
        let voices = AVSpeechSynthesisVoice.speechVoices()
            .filter { !$0.voiceTraits.contains(.isNoveltyVoice) && $0.quality != .default }
        let exact = voices.filter { $0.language == language }
        let family = voices.filter { $0.language.hasPrefix(base + "-") }
        return (exact.isEmpty ? family : exact).max { $0.quality.rawValue < $1.quality.rawValue }
            ?? AVSpeechSynthesisVoice(language: language)
    }

    private func utteranceEnded(_ id: ObjectIdentifier) {
        waiting.removeValue(forKey: id)?.resume(returning: true)
    }
 
    // VoiceOver stuff
 
    private func announceWithVoiceOver(_ text: String, isImportant: Bool) async {
        voiceOverFinished(voiceOverWaiter?.text) // never leave an older waiter hanging
        let announcement = NSAttributedString(string: text, attributes: [
            .accessibilitySpeechAnnouncementPriority: isImportant ? UIAccessibilityPriority.high : .default,
            // Queue behind what VoiceOver is currently reading rather than cutting them off
            .accessibilitySpeechQueueAnnouncement: true,
        ])
        // VoiceOver can drop announcements, so put bounds on waiting
        let timeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2 + Double(text.count) / 12))
            self?.voiceOverFinished(text)
        }
        await withCheckedContinuation { continuation in
            voiceOverWaiter = (text, continuation)
            UIAccessibility.post(notification: .announcement, argument: announcement)
        }
        timeout.cancel()
    }
 
    private func voiceOverFinished(_ text: String?) {
        guard let waiter = voiceOverWaiter, waiter.text == text else { return }
        voiceOverWaiter = nil
        waiter.continuation.resume()
    }
}
 
extension SpeechOutput: AVSpeechSynthesizerDelegate {
    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, willSpeakRangeOfSpeechString range: NSRange,
                                       utterance: AVSpeechUtterance) {
        Task { @MainActor in self.lastWordAt = .now }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        let id = ObjectIdentifier(utterance)
        Task { @MainActor in self.utteranceEnded(id) }
    }
 
    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        let id = ObjectIdentifier(utterance)
        Task { @MainActor in self.utteranceEnded(id) }
    }
}
