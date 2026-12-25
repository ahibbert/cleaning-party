import XCTest
@testable import CleaningParty

final class PartySettingsTests: XCTestCase {
    func testAudioURLValidationAcceptsHTTPAndHTTPSAndRejectsInvalidLinks() {
        var settings = PartySettings()

        settings.audioURL = "https://music.example.com/playlist"
        XCTAssertNotNil(settings.validatedAudioURL)
        XCTAssertTrue(settings.hasValidAudioURL)

        settings.audioURL = "http://podcasts.example.com/show"
        XCTAssertNotNil(settings.validatedAudioURL)
        XCTAssertTrue(settings.hasValidAudioURL)

        for link in ["", "music.example.com/playlist", "file:///music", "https:///missing-host", "https://"] {
            settings.audioURL = link
            XCTAssertNil(settings.validatedAudioURL, "Unexpected playable URL for \(link)")
            XCTAssertEqual(settings.hasValidAudioURL, link.isEmpty)
        }

        settings.audio = "Quiet"
        XCTAssertTrue(settings.hasValidAudioURL)
        XCTAssertNil(settings.validatedAudioURL)
    }

    func testWrapUpStyleDecodesFromLegacyPayloadsAndRoundTrips() throws {
        // A pre-1.2.0 settings payload has every other key but no wrapUpStyle.
        let encoded = try JSONEncoder().encode(PartySettings())
        var json = try JSONSerialization.jsonObject(with: encoded) as! [String: Any]
        json.removeValue(forKey: "wrapUpStyle")
        let legacy = try JSONDecoder().decode(PartySettings.self, from: JSONSerialization.data(withJSONObject: json))
        XCTAssertNil(legacy.wrapUpStyle)
        XCTAssertEqual(legacy.wrapUpStyleMode, .attributed)
        var settings = PartySettings()
        settings.wrapUpStyle = WrapUpStyle.namesNoTotals.rawValue
        let roundTripped = try JSONDecoder().decode(PartySettings.self, from: JSONEncoder().encode(settings))
        XCTAssertEqual(roundTripped.wrapUpStyleMode, .namesNoTotals)
        settings.wrapUpStyle = "something-unknown"
        XCTAssertEqual(settings.wrapUpStyleMode, .attributed)
    }
}
