import Foundation
import Testing
@testable import AccessAble

struct SettingsPreferencesDecodeTests {
    @Test
    func decodesSavedSettingsWithoutPointToScan() throws {
        let json = """
        {
          "phoneAimingHelp": false,
          "usesMetricUnits": true,
          "autoRepeat": "once",
          "prioritizedTopics": ["directions"],
          "unpromptedTopics": ["structureBasics"],
          "promptedTopics": ["signsAndText"],
          "usesSystemScreenReader": false,
          "quickSettingsEnabled": false
        }
        """.data(using: .utf8)!
        let decoded = try JSONDecoder().decode(SettingsPreferences.self, from: json)
        #expect(decoded.pointToScan == false)
        #expect(decoded.phoneAimingHelp == false)
        #expect(decoded.usesMetricUnits == true)
        #expect(decoded.usesSystemScreenReader == false)
        #expect(decoded.quickSettingsEnabled == false)
    }

    @Test
    func missingFieldsTakeTheirDefaults() throws {
        let json = #"{ "phoneAimingHelp": false, "autoRepeat": "twice" }"#.data(using: .utf8)!
        let decoded = try JSONDecoder().decode(SettingsPreferences.self, from: json)
        var expected = SettingsPreferences.default
        expected.phoneAimingHelp = false
        #expect(decoded == expected)
    }

    // T50 moved the topic lists and Auto Repeat to the profile; what a user chose before
    // that is carried over the first time the app loads.
    @Test @MainActor
    func choicesSavedBeforeT50MoveToTheProfile() throws {
        let suite = "SettingsPreferencesDecodeTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        var oldProfile = try JSONSerialization.jsonObject(with: JSONEncoder().encode(GuidanceProfile.lowVision)) as! [String: Any]
        for key in ["prioritizedTopics", "unpromptedTopics", "promptedTopics", "directionRepeat"] { oldProfile[key] = nil }
        defaults.set(try JSONSerialization.data(withJSONObject: oldProfile), forKey: "guidanceProfile")
        defaults.set(Data(#"{ "autoRepeat": "twice", "unpromptedTopics": ["directions"], "promptedTopics": ["signsAndText"] }"#.utf8),
                     forKey: "settingsPreferences")

        let app = AppViewModel(defaults: defaults, services: .preview)
        #expect(app.profile.visionLevel == .lowVision)
        #expect(app.profile.autoRepeat == .twice)
        #expect(app.profile.unpromptedTopics == [.directions])
        #expect(app.profile.promptedTopics == [.signsAndText])
        #expect(app.profile.prioritizedTopics == GuidanceProfile.default.prioritizedTopics)
    }

    @Test
    func emptySettingsDecodeAsDefaults() throws {
        let decoded = try JSONDecoder().decode(SettingsPreferences.self, from: Data("{}".utf8))
        #expect(decoded == SettingsPreferences.default)
    }

    @Test
    func roundTripsPointToScan() throws {
        var preferences = SettingsPreferences.default
        preferences.pointToScan = true
        let decoded = try JSONDecoder().decode(SettingsPreferences.self, from: JSONEncoder().encode(preferences))
        #expect(decoded == preferences)
    }
}
