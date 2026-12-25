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
}
