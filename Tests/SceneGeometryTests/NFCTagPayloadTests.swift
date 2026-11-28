import Foundation
import Testing

@testable import SceneGeometry

// NFC stickers — reading a tag's URI and saying what it names.
//
// The decoder's job is as much refusal as parsing: a sticker on a public wall is untrusted
// input, so most of these tests are about what a tag is not allowed to do.

@Suite("NFC tags: reading a sticker's URI")
struct TagPayloadDecodingTests {
    @Test("a well-formed tag decodes to its record, name and kind")
    func valid() throws {
        let payload = try #require(TagPayload.decode("accessable://place?name=Room%20342&kind=room"))
        #expect(payload.record == .place)
        #expect(payload.name == "Room 342")
        #expect(payload.kind == .room)
    }

    @Test("the name is percent-decoded")
    func percentDecoding() {
        #expect(TagPayload.decode("accessable://place?name=Dr%20Patel%27s%20Office")?.name == "Dr Patel's Office")
    }

    @Test("kind is optional")
    func kindOptional() throws {
        let payload = try #require(TagPayload.decode("accessable://place?name=Kitchen"))
        #expect(payload.kind == nil)
    }

    @Test("a kind this version does not know is ignored, not refused")
    func unknownKind() throws {
        // Forward compatibility: a tag written for a later app still reads here.
        let payload = try #require(TagPayload.decode("accessable://place?name=Room%20342&kind=helipad"))
        #expect(payload.kind == nil)
        #expect(payload.name == "Room 342")
    }

    @Test("the scheme is matched without regard to case, because URL schemes are case-insensitive")
    func schemeCase() {
        #expect(TagPayload.decode("ACCESSABLE://place?name=Kitchen") != nil)
    }

    @Test(
        "anything that is not one of our tags is refused",
        arguments: [
            "https://example.com/place?name=Room%20342",  // another scheme entirely
            "accessable://route?name=Room%20342",         // a record this version does not know
            "accessable://place?label=Room%20342",        // no name
            "accessable://place",                         // no query at all
            "accessable://place?name=",                   // an empty name
            "accessable://place?name=%20%20%20",          // whitespace dressed up as a name
            "accessable://place?name=---",                // punctuation with nothing to say
            "not a uri at all",
            "",
        ]
    )
    func refused(uri: String) {
        #expect(TagPayload.decode(uri) == nil)
    }
}

@Suite("NFC tags: cleaning a hostile payload")
struct TagPayloadCleaningTests {
    @Test("a newline becomes a space instead of welding two words together")
    func controlCharacters() {
        // "Room342" would be a different room. The control character must not simply vanish.
        #expect(TagPayload.decode("accessable://place?name=Room%0A342")?.name == "Room 342")
        #expect(TagPayload.decode("accessable://place?name=Room%09342")?.name == "Room 342")
    }

    @Test("runs of whitespace collapse and the ends are trimmed")
    func whitespace() {
        #expect(TagPayload.decode("accessable://place?name=%20%20Room%20%20%20342%20%20")?.name == "Room 342")
    }

    @Test("an over-long name is clamped rather than refused, and not left ending mid-word")
    func clamping() throws {
        let long = String(repeating: "Chemistry ", count: 20)
        let payload = try #require(TagPayload.decode("accessable://place?name=\(long.addingPercentEncoding(withAllowedCharacters: .alphanumerics)!)"))
        #expect(payload.name.count <= TagPayload.maximumNameLength)
        #expect(!payload.name.hasSuffix(" "))
        // Clamped, not mangled: what survives is a prefix of what the tag said.
        #expect(long.hasPrefix(payload.name))
    }

    @Test("a single word longer than the limit is still clamped")
    func clampingWithoutWordBoundary() throws {
        let payload = try #require(TagPayload.decode("accessable://place?name=\(String(repeating: "a", count: 200))"))
        #expect(payload.name.count == TagPayload.maximumNameLength)
    }
}

@Suite("NFC tags: a tag speaks in the sign reader's words")
struct TagPayloadReadingTests {
    @Test("a tag naming a room reads as a room, with the number pulled out")
    func room() throws {
        let payload = try #require(TagPayload.decode("accessable://place?name=RM.%20342%20Chemistry%20Lab"))
        let reading = try #require(payload.reading)
        #expect(reading.category == .room)
        #expect(reading.roomNumber == "342")
        // Exactly what the camera would say reading the same plaque.
        #expect(payload.spokenName == "Room 342, Chemistry Lab")
    }

    @Test("a plain label has no sign grammar to find and is spoken as the tag wrote it")
    func plainLabel() throws {
        let payload = try #require(TagPayload.decode("accessable://place?name=Kitchen"))
        #expect(payload.reading == nil)
        #expect(payload.spokenName == "Kitchen")
    }

    @Test("a kind on the tag names a plain label's category, since whoever placed it could see")
    func kindSuppliesCategory() throws {
        let payload = try #require(TagPayload.decode("accessable://place?name=Kitchen&kind=office"))
        let reading = try #require(payload.reading)
        #expect(reading.category == .office)
        #expect(payload.spokenName == "Kitchen")
    }

    @Test("a kind on the tag overrides what the text implies")
    func kindOverridesText() throws {
        let payload = try #require(TagPayload.decode("accessable://place?name=Room%20342&kind=restroom"))
        #expect(payload.reading?.category == .restroom)
        // The override is about what the thing is, not about renaming it.
        #expect(payload.spokenName == "Room 342")
    }

    @Test("an elevator panel and an exit read as themselves")
    func otherKinds() {
        #expect(TagPayload.decode("accessable://place?name=ELEVATOR")?.spokenName == "Elevator")
        #expect(TagPayload.decode("accessable://place?name=EMERGENCY%20EXIT")?.spokenName == "Emergency exit")
    }
}

@Suite("NFC tags: what the user hears")
struct TagAnnouncerTests {
    private func payload(_ name: String) throws -> TagPayload {
        let encoded = name.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? name
        return try #require(TagPayload.decode("accessable://place?name=\(encoded)"))
    }

    @Test("a scan is announced as a landmark, in one sentence ending in a period")
    func sentence() throws {
        let event = TagAnnouncer().announcement(for: try payload("RM. 342 Chemistry Lab"))
        #expect(event.category == .landmark)
        #expect(event.priority == .normal)
        #expect(event.text == "Room 342, Chemistry Lab.")
    }

    @Test("a scan is a deliberate act, so it carries the source that bypasses the user's filters")
    func source() throws {
        // GuidanceProfile.allows lets .userInteraction through whatever verbosity and category
        // settings say. A tag the user went and touched must not be silently filtered.
        #expect(TagAnnouncer().announcement(for: try payload("Kitchen")).source == .userInteraction)
    }

    @Test("a scan carries no dedup key, so tapping the same tag twice speaks twice")
    func noDedupKey() throws {
        // The engine drops a repeated dedupKey inside its window. Someone who taps again did it
        // because they did not catch it the first time.
        let tag = try payload("Kitchen")
        let announcer = TagAnnouncer()
        #expect(announcer.announcement(for: tag).dedupKey == nil)
        #expect(announcer.announcement(for: tag).dedupKey == nil)
    }

    @Test("a scan expires late enough to survive a queue, and is not a hazard or haptic")
    func lifetime() throws {
        let now = Date(timeIntervalSinceReferenceDate: 0)
        let event = TagAnnouncer().announcement(for: try payload("Kitchen"), now: now)
        let expiry = try #require(event.expiresAt)
        #expect(expiry.timeIntervalSince(now) == 10)
        #expect(!event.isExpired(at: now.addingTimeInterval(5)))
        #expect(event.isExpired(at: now.addingTimeInterval(11)))
        #expect(event.haptic == nil)
        #expect(event.distance == nil)
        #expect(event.bearing == nil)
    }
}
