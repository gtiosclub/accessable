import Foundation
import Synchronization
#if canImport(FoundationModels)
import FoundationModels
#endif

// T24: what Ask AI is allowed to say. Short answers, honest when unsure, never that a
// street is safe to cross, no repeating itself, urgent hazards first.
//
// The rules sit in two places. The model is told them (`AskAIRules.instructions`), and
// every answer — the model's or the template's — goes through `AskAIPolicy` afterwards,
// because a small on-device model doesn't always follow instructions.

/// Answers with the T24 rules applied. Wraps the on-device model (or the template where
/// Apple Intelligence is unavailable) and keeps what it said recently, so a repeated
/// question gets a short "same as before" instead of the same sentences again. Answers
/// follow the user's T23 ranking in `settings`.
final class RuledAskAIResponder: AskAIResponder {
    private let model: any AskAIResponder
    private let policy: AskAIPolicy
    private let settings: AskAISettings
    private let now: @Sendable () -> Date
    private let usesMetricUnits: @Sendable () -> Bool
    private let history = Mutex<[(sentence: String, at: Date)]>([])

    /// `model` defaults to the on-device model reading the same `settings`.
    init(
        settings: AskAISettings = AskAISettings(),
    usesMetricUnits: @escaping @Sendable () -> Bool = { true },
        model: (any AskAIResponder)? = nil,
        policy: AskAIPolicy = AskAIPolicy(),
        now: @escaping @Sendable () -> Date = { .now }
    ) {
        self.settings = settings
        self.usesMetricUnits = usesMetricUnits
        self.model = model ?? RuledOnDeviceResponder(settings: settings, usesMetricUnits: usesMetricUnits)
        self.policy = policy
        self.now = now
    }

    func answer(_ question: String, facts: ImageFacts) async throws -> String {
        try await answer(question, facts: facts, conversation: [])
    }

    func answer(_ question: String, facts: ImageFacts, conversation: [AskAITurn]) async throws -> String {
        let raw = try await model.answer(question, facts: facts, conversation: conversation)
        let time = now()
        return history.withLock { history in
            history.removeAll { time.timeIntervalSince($0.at) > policy.repeatWindow }
            let result = policy.apply(
                raw, question: question, facts: facts,
                priorities: settings.priorities,
                recentlySaid: Set(history.map(\.sentence)),
                usesMetricUnits: usesMetricUnits()
            )
            history += result.newlySaid.map { ($0, time) }
            return result.answer
        }
    }
}

/// The rules applied to an answer after it is generated. Pure, so each rule is testable.
struct AskAIPolicy: Sendable {
    /// Sentences of answer content kept, not counting a hazard warning or crossing caveat.
    var maxSentences = 2
    /// Words of answer content kept; whole sentences are dropped to fit, never cut mid-way.
    var maxWords = 40
    /// How long a sentence counts as already said.
    var repeatWindow: TimeInterval = 30
    /// Hazards this close are mentioned first if the answer doesn't mention them.
    var urgentHazardDistance: Double = 2
    var urgentObstacleDistance: Double = 1.5

    static let cannotTell = "I can't tell from this picture."
    static let crossingCaveat = "I can't tell if it's safe to cross."
    /// Prefixes a short repeat when everything in the answer was said moments ago: the
    /// user may have missed it, so they still get the gist, once.
    static let sameAsBefore = "Same as before:"

    struct Result: Equatable {
        let answer: String
        /// Normalized content sentences spoken this time, for the repeat check.
        let newlySaid: [String]
    }

    /// `recentlySaid` holds normalized sentences (see `normalized(_:)`) from recent answers.
    /// Content is put in `priorities` order (T23) before it is cut to length, so what the
    /// user ranks highest is what survives the cut.
    func apply(
        _ answer: String,
        question: String,
        facts: ImageFacts,
        priorities: AIPriorities = .default,
        recentlySaid: Set<String> = [],
        usesMetricUnits: Bool = true
    ) -> Result {
        let asksAboutCrossing = Self.asksAboutCrossing(question)

        // Nothing was found, so anything the model says beyond that is invented.
        guard !facts.isEmpty else {
            return Result(answer: asksAboutCrossing ? "\(Self.crossingCaveat) \(Self.cannotTell)" : Self.cannotTell, newlySaid: [])
        }

        let allowed = priorities.ordered(
            Self.sentences(in: answer).map(Self.withoutHeading).filter { !Self.claimsSafety($0) },
            facts: facts
        )
        let content = fit(allowed.filter { !recentlySaid.contains(Self.normalized($0)) })

        var spoken: [String] = []
        if let hazard = urgentHazard(in: facts, notMentionedIn: answer, usesMetricUnits: usesMetricUnits) {
            spoken.append(hazard)
        }
        if asksAboutCrossing {
            spoken.append(Self.crossingCaveat)
        }
        if !content.isEmpty {
            spoken += content
        } else if let first = allowed.first {
            spoken.append("\(Self.sameAsBefore) \(first)")
        } else if spoken.isEmpty {
            spoken.append(Self.cannotTell)
        }
        return Result(answer: spoken.joined(separator: " "), newlySaid: content.map(Self.normalized))
    }

    /// The first sentences that fit the sentence and word limits; always at least one.
    private func fit(_ sentences: [String]) -> [String] {
        var kept: [String] = []
        var words = 0
        for sentence in sentences.prefix(maxSentences) {
            let count = sentence.split(separator: " ").count
            if !kept.isEmpty && words + count > maxWords { break }
            kept.append(sentence)
            words += count
        }
        return kept
    }

    /// The nearest close hazard the answer leaves out, as a sentence. Drop-offs and steps
    /// first, then obstacles. Safety repeats: this is never suppressed as "already said".
    private func urgentHazard(in facts: ImageFacts, notMentionedIn answer: String, usesMetricUnits: Bool) -> String? {
        let spoken = answer.lowercased()
        let ground = facts.elevationHazards
            .filter { $0.type != .unknown && Double($0.distance) <= urgentHazardDistance }
            .min { $0.distance < $1.distance }
        if let ground {
            let words = ground.type == .dropOff ? ["drop"] : ["step", "kerb", "curb", "stair"]
            return words.contains(where: spoken.contains) ? nil : SpokenPhrasing.describe(ground, usesMetricUnits: usesMetricUnits)
        }
        let obstacle = facts.detections
            .filter { $0.isHazard && ($0.distance ?? .infinity) <= urgentObstacleDistance }
            .min { ($0.distance ?? .infinity) < ($1.distance ?? .infinity) }
        if let obstacle, !spoken.contains(obstacle.label.lowercased()) {
            return SpokenPhrasing.describe(obstacle, usesMetricUnits: usesMetricUnits)
        }
        return nil
    }

    // MARK: - Text rules

    static func asksAboutCrossing(_ question: String) -> Bool {
        let words = Set(question.lowercased().split { !$0.isLetter }.map(String.init))
        return !words.isDisjoint(with: ["cross", "crossing", "crosswalk", "crosswalks", "crossings"])
            || (words.contains("safe") && !words.isDisjoint(with: ["street", "road", "traffic", "go", "walk"]))
    }

    /// True for a sentence telling the user something is safe or clear to cross or walk.
    /// A negated sentence ("I can't tell if it's safe to cross") is not a claim.
    /// The negation has to be in the claim's own clause: in "There aren't any cars, so you
    /// can cross." the "n't" negates the cars, not the crossing, so it is still a claim.
    static func claimsSafety(_ sentence: String) -> Bool {
        let text = sentence.lowercased().replacingOccurrences(of: "’", with: "'")
        let negations = ["not ", "n't", "never", "cannot", "unable", "unsure"]
        let clauseBreaks = [",", ";", ":", "—", " so ", " but ", " and ", " because ", " since "]
        let claims = [
            #"\bsafe to (cross|go|walk|proceed)"#,
            #"\b(clear|okay|ok|fine|good) to (cross|go|walk|proceed)"#,
            #"\byou (can|may|could|should) (now )?(cross|go ahead|proceed|walk across)"#,
            #"\b(it'?s|it is|looks|seems|appears) (to be )?(safe|clear)\b"#,
            #"\b(path|way|street|road|crossing|crosswalk|coast) (is|looks|seems) (clear|safe)"#,
        ]
        for claim in claims {
            var searchStart = text.startIndex
            while let match = text.range(of: claim, options: .regularExpression, range: searchStart ..< text.endIndex) {
                let before = text[..<match.lowerBound]
                let clauseStart = clauseBreaks
                    .compactMap { before.range(of: $0, options: .backwards)?.upperBound }
                    .max() ?? text.startIndex
                if !negations.contains(where: text[clauseStart ..< match.upperBound].contains) { return true }
                searchStart = match.upperBound
            }
        }
        return false
    }

    /// Splits after ".", "!" or "?" followed by a space, so "2.5 metres" stays whole.
    /// Every sentence comes back ending in punctuation.
    static func sentences(in text: String) -> [String] {
        var sentences: [String] = []
        var current = ""
        var previous: Character?
        for character in text {
            if character.isWhitespace, let previous, ".!?".contains(previous) {
                sentences.append(current)
                current = ""
            } else if !(current.isEmpty && character.isWhitespace) {
                current.append(character)
            }
            previous = character
        }
        sentences.append(current)
        return sentences
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { $0.contains(where: \.isLetter) }
            .map { ".!?".contains($0.last!) ? $0 : $0 + "." }
    }

    /// The model sometimes copies a heading from its fact list ("People: Person 2 metres
    /// ahead."); that reads badly aloud, so it is removed.
    static func withoutHeading(_ sentence: String) -> String {
        // Includes the surroundings (T21) and location (T22) prompts' headings.
        let heading = #"^\s*[-•]?\s*(text( in the picture)?|people|hazards( and obstacles)?|hazards, steps and obstacles|hazards the camera sees|other objects( nearby)?|landmarks( nearby)?|what the scene probably contains|doors, entrances and what the scene probably contains|where the user is|signs( and text)?|signs the camera read)\s*:\s*"#
        guard let range = sentence.range(of: heading, options: [.regularExpression, .caseInsensitive]) else { return sentence }
        let rest = sentence[range.upperBound...]
        return rest.prefix(1).uppercased() + rest.dropFirst()
    }

    /// Lowercased letters, digits and single spaces, for comparing sentences.
    static func normalized(_ sentence: String) -> String {
        sentence.lowercased()
            .split { !$0.isLetter && !$0.isNumber }
            .joined(separator: " ")
    }
}

/// What the on-device model is told under T24. Replaces T19's instructions for answers
/// that go through `RuledAskAIResponder`; the fact list is T19's `AskAIPrompt.prompt`.
enum AskAIRules {
    static let instructions = """
        You help a blind or low-vision person understand what their phone camera sees. \
        You cannot see the picture. You get a list of what on-device vision found: \
        objects, people and ground hazards with their direction and distance, \
        text and where it is, and what the scene probably contains.
        Rules:
        - Answer in one or two short sentences, under 30 words, using only that list.
        - If a hazard is close ahead, mention it first.
        - If the list does not answer the question, say you can't tell from this picture. \
        Never guess room numbers, signs, directions or objects that are not in the list.
        - Items marked uncertain, and colours, are estimates: say an object might be there, \
        or looks a colour.
        - Never say a street, crossing or path is safe or clear, or that the user can cross. \
        You cannot judge traffic.
        - Don't repeat yourself.
        - Speak in plain sentences. Don't copy the list's headings or dashes.
        - Earlier questions and answers may come first, so a follow-up like "what about the \
        door?" makes sense. They were about earlier views: answer from the current list only.
        """

    /// Detections below this are passed to the model as uncertain.
    static let uncertainBelow: Float = 0.7

    /// The facts grouped by `AIInfoCategory` in the user's order (T23), with T19's wording
    /// for each item, then the question.
    static func prompt(
        question: String, facts: ImageFacts, priorities: AIPriorities = .default, conversation: [AskAITurn] = [], usesMetricUnits: Bool = true
    ) -> String {
        var lines: [String] = []
        if let transcript = AskAIConversation.transcript(of: conversation) {
            lines += [transcript, "", "Now, from the current camera view:"]
        }
        let uncertain = facts.detections
            .filter { $0.origin != .geometric && $0.confidence < uncertainBelow }
            .map(\.label)
            .reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
        if !uncertain.isEmpty {
            lines.append("Uncertain detections, say they might be there: \(uncertain.joined(separator: ", ")).")
        }
        if facts.isEmpty {
            lines.append("Vision found nothing it could read or recognize in the picture.")
        } else {
            lines.append("The user wants to hear about these first, in this order: \(priorities.order.map { $0.displayName.lowercased() }.joined(separator: ", ")). Answer in that order.")
        }

        func describe(_ detection: Detection) -> String {
            let color = facts.detectionColors[detection.id].map { " Main colour: \($0)." } ?? ""
            return "- \(SpokenPhrasing.describe(detection, usesMetricUnits: usesMetricUnits))\(color)"
        }
        let hazards = facts.elevationHazards.map { "- \(SpokenPhrasing.describe($0, usesMetricUnits: usesMetricUnits))" }
            + facts.detections.filter { $0.isHazard && $0.label != "person" }.map(describe)
        var people = facts.detections.filter { $0.label == "person" }.map(describe)
        if !facts.people.isEmpty {
            people.append("- \(facts.people.count) seen in the picture, \(facts.people.map { AskAIPrompt.position(of: $0) }.joined(separator: "; ")).")
        }
        let text = facts.text.map { "- \"\($0.string)\", \(AskAIPrompt.position(of: $0.boundingBox))" }
        let landmarks = facts.labels.isEmpty ? [] : ["- Whole-picture guesses, no position: \(facts.labels.joined(separator: ", "))."]
        let sections: [AIInfoCategory: (title: String, lines: [String])] = [
            .hazards: ("Hazards and obstacles:", hazards),
            .people: ("People:", people),
            .signsText: ("Text in the picture:", text),
            .landmarks: ("What the scene probably contains:", landmarks),
        ]
        for category in priorities.order {
            guard let section = sections[category], !section.lines.isEmpty else { continue }
            lines.append(section.title)
            lines += section.lines
        }
        let others = facts.detections.filter { !$0.isHazard && $0.label != "person" }.map(describe)
        if !others.isEmpty {
            lines.append("Other objects:")
            lines += others
        }
        lines.append("")
        lines.append("Question: \(question)")
        return lines.joined(separator: "\n")
    }
}

/// The on-device model with the T24 instructions and the user's T23 ranking; the T19
/// template where Apple Intelligence is unavailable or the model fails.
struct RuledOnDeviceResponder: AskAIResponder {
    var settings = AskAISettings()
    var usesMetricUnits: @Sendable () -> Bool = { true }

    func answer(_ question: String, facts: ImageFacts) async throws -> String {
        try await answer(question, facts: facts, conversation: [])
    }

    func answer(_ question: String, facts: ImageFacts, conversation: [AskAITurn]) async throws -> String {
        #if canImport(FoundationModels)
        if #available(iOS 26, macOS 26, *), SystemLanguageModel.default.isAvailable {
            do {
                let session = LanguageModelSession(instructions: AskAIRules.instructions)
                let prompt = AskAIRules.prompt(
                    question: question, facts: facts, priorities: settings.priorities, conversation: conversation,
                    usesMetricUnits: usesMetricUnits()
                )
                return try await session.respond(to: prompt).content
            } catch {
                try Task.checkCancellation()
            }
        }
        #endif
        return TemplateAskAIResponder(
            usesMetricUnits: usesMetricUnits()
        ).answer(question, facts: facts)
    }
}
