import CoreGraphics
import Foundation
import Testing
@testable import SceneGeometry

/// Fixes made when merging T21 (#307) and T22 (#308).
@Suite("Describe surroundings and location: what is never lost")
struct DescribeModeFixesTests {
    private struct Template: LocationResponding {
        func answer(context: PlaceContext, facts: ImageFacts) async throws -> String {
            LocationTemplate.describe(context: context)
        }
    }

    private struct Says: AskAIResponder {
        let text: String
        func answer(_ question: String, facts: ImageFacts) async throws -> String { text }
    }

    private struct NoImageFacts: ImageFactExtracting {
        func facts(from imageData: Data, colorsFor detections: [Detection]) throws -> ImageFacts { ImageFacts() }
    }

    private struct Immediately: AskAIExtractionScheduling {
        func schedule(_ work: @escaping @Sendable () -> Void) { work() }
    }

    private func describer(saying text: String) -> SurroundingsDescriber {
        SurroundingsDescriber(model: Says(text: text), extractor: NoImageFacts(), extractionScheduler: Immediately())
    }

    @Test("a filtered-out safety claim doesn't become \"Nothing detected nearby.\" when a car was seen")
    func seenThingsAreNotNothing() async throws {
        let car = Detection(
            label: "car", confidence: 0.9, boundingBox: CGRect(x: 0.4, y: 0.4, width: 0.2, height: 0.2),
            distance: 6, bearing: .ahead, origin: .model, isHazard: true
        )
        let answer = try await describer(saying: "It looks clear to walk.")
            .describe(imageData: Data(), observation: SceneObservation(detections: [car])).answer
        #expect(answer != SurroundingsDescriber.nothingNearby)
        #expect(answer.localizedCaseInsensitiveContains("car"))
    }

    @Test("an empty view is still \"Nothing detected nearby.\"")
    func emptyIsNothing() async throws {
        let answer = try await describer(saying: "The path looks clear.").describe(imageData: Data()).answer
        #expect(answer == SurroundingsDescriber.nothingNearby)
    }

    @Test("only a heading says which way the user faces, not \"can't tell from this picture\"")
    func headingOnly() async throws {
        let answer = try await LocationNarrator(responder: Template()).describe(context: PlaceContext(street: nil, heading: 0))
        #expect(answer == "I can't tell which street you're on. You're facing north.")
    }

    @Test("a rough position is always said, however many landmarks there are")
    func roughPositionIsKept() async throws {
        let context = PlaceContext(street: "Ferst Drive", heading: 0, positionAccuracy: 80, landmarks: [
            PlaceLandmark(name: "Klaus", bearing: nil, distance: 40),
            PlaceLandmark(name: "Clough", bearing: nil, distance: 60),
            PlaceLandmark(name: "CRC", bearing: nil, distance: 90),
        ])
        let answer = try await LocationNarrator(responder: Template()).describe(context: context)
        #expect(answer.hasSuffix("Your position may be off by about 80 metres."))
    }

    @Test("the new prompts' headings aren't read aloud")
    func headingsAreStripped() {
        #expect(AskAIPolicy.withoutHeading("Hazards, steps and obstacles: car ahead") == "Car ahead")
        #expect(AskAIPolicy.withoutHeading("Where the user is: Ferst Drive") == "Ferst Drive")
        #expect(AskAIPolicy.withoutHeading("Landmarks nearby: Klaus") == "Klaus")
    }
}
