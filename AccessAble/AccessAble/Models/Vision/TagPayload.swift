import Foundation

// NFC stickers: what a tag stuck to a door plaque or an elevator panel names.
// Owner: Computer Vision (1.3), beside the sign reader it shares its vocabulary with.
//
// A tag answers "what am I touching", not "what is around me": the read range is a few
// centimetres, so by the time a tag is read the user's hand is already on the thing. The camera
// reads a plaque optically and a tag reads the same plaque by touch, so both go through
// `SignInterpreter` and come out as the same sentence.
//
// Tag content is untrusted. A sticker in a public corridor can be peeled off, painted over or
// swapped, so everything here treats the payload as a hostile string: only one scheme is
// accepted, the name is stripped and clamped, and nothing on a tag can choose how urgently it
// is spoken.

/// A decoded NFC sticker. Built only by `decode(_:)`, so an instance is always valid.
struct TagPayload: Equatable, Sendable {
    /// Which kind of record a tag carries, from the URI's host. Unknown records are refused
    /// rather than guessed at, so an older app ignores a tag written for a later one.
    enum Record: String, Sendable {
        /// A named place: a door plaque, a room number, an elevator panel.
        case place
    }

    var record: Record
    /// What the sticker names, cleaned and clamped. Kept as the person who wrote the tag
    /// spelled it: they are labelling the place deliberately.
    var name: String
    /// The kind written on the tag, when it named one the app knows. A tag may say what it is
    /// stuck to even when the text alone doesn't give it away.
    var kind: SignReading.Category?

    /// The only scheme a tag may use.
    static let scheme = "accessable"
    /// Long enough for "Room 342, Chemistry Lab", short enough that one sticker cannot hold the
    /// speech queue. A tag past this is clamped, not refused: a too-long label is a mistake by
    /// whoever wrote it, and saying most of it beats saying nothing.
    static let maximumNameLength = 60

    /// Reads a tag's URI, or nil when it isn't one of ours.
    ///
    /// Expects `accessable://place?name=Room%20342&kind=room`. `name` is required; `kind` is
    /// optional and ignored when it names something this version doesn't know.
    static func decode(_ uri: String) -> TagPayload? {
        guard let components = URLComponents(string: uri),
              components.scheme?.lowercased() == scheme,
              let host = components.host,
              let record = Record(rawValue: host.lowercased()),
              let items = components.queryItems,
              let rawName = items.first(where: { $0.name == "name" })?.value
        else { return nil }

        let name = clamped(cleaned(rawName))
        // A name with no letters or digits is punctuation or whitespace dressed up as a label.
        guard name.contains(where: { $0.isLetter || $0.isNumber }) else { return nil }

        let kind = items.first { $0.name == "kind" }?.value
            .flatMap { SignReading.Category(rawValue: $0.lowercased()) }
        return TagPayload(record: record, name: name, kind: kind)
    }

    /// The sign this tag names, when its text reads as one.
    ///
    /// nil for a plain label like "Kitchen", which has no sign grammar to find and is spoken as
    /// it is. A `kind` on the tag overrides what the text implies, because whoever placed the
    /// sticker could see what they were sticking it to.
    var reading: SignReading? {
        if var interpreted = SignInterpreter.interpret([name]) {
            if let kind { interpreted.category = kind }
            return interpreted
        }
        guard let kind else { return nil }
        return SignReading(category: kind, title: name)
    }

    /// What to say: the sign's normalized title ("RM. 342" reads as "Room 342"), or the tag's
    /// own words when it isn't a sign.
    var spokenName: String { reading?.spokenTitle ?? name }

    /// Control characters out, runs of whitespace collapsed to single spaces, ends trimmed. A
    /// tag cannot smuggle a line break into speech or pad a label out with spaces.
    ///
    /// Controls become spaces rather than vanishing: dropping the newline in "Room\n342" would
    /// weld it into "Room342", which reads as a different thing entirely.
    private static func cleaned(_ raw: String) -> String {
        let spaced = raw.unicodeScalars.map { CharacterSet.controlCharacters.contains($0) ? " " : Character($0) }
        return String(spaced)
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
    }

    /// Cuts an over-long name at a word boundary where there is one near the end, so a clamped
    /// label doesn't trail off mid-word.
    private static func clamped(_ text: String) -> String {
        guard text.count > maximumNameLength else { return text }
        let head = text.prefix(maximumNameLength)
        guard let lastSpace = head.lastIndex(of: " "),
              head.distance(from: head.startIndex, to: lastSpace) >= maximumNameLength / 2
        else { return String(head) }
        return String(head[head.startIndex..<lastSpace])
    }
}
