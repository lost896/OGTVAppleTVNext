import XCTest
@testable import OGTVModels

final class PlaybackPolicyTests: XCTestCase {
    func testOverlappingCuesAndSeeking() {
        let cues = [CaptionCue(start: 1, end: 10, text: "Long"), CaptionCue(start: 2, end: 3, text: "Short")]
        XCTAssertEqual(CaptionTimeline.text(at: 2.5, cues: cues), "Long\nShort")
        XCTAssertEqual(CaptionTimeline.text(at: 4, cues: cues), "Long")
        XCTAssertNil(CaptionTimeline.text(at: 10, cues: cues))
        XCTAssertEqual(CaptionTimeline.text(at: 1.5, cues: cues), "Long")
        XCTAssertNil(CaptionTimeline.text(at: .nan, cues: cues))
    }

    func testWebVTTWhitespaceSettingsAndEntities() {
        let text = "WEBVTT\r\n\r\n1\r\n 00:01.000 --> 00:03.000 align:center\r\n<i>A &amp; B</i>\r\n"
        XCTAssertEqual(CaptionTimeline.parse(text), [CaptionCue(start: 1, end: 3, text: "A & B")])
        XCTAssertNil(CaptionTimeline.timestamp("00:NaN"))
        XCTAssertNil(CaptionTimeline.timestamp("00:61"))
        XCTAssertNil(CaptionTimeline.timestamp("-1:02"))
    }

    func testResumePolicyNeverResumesCompletedFilm() {
        XCTAssertTrue(ViewingProgressPolicy.canResume(position: 30, duration: 100))
        XCTAssertTrue(ViewingProgressPolicy.canResume(position: 30, duration: 0))
        XCTAssertFalse(ViewingProgressPolicy.canResume(position: 90, duration: 100))
        XCTAssertFalse(ViewingProgressPolicy.canResume(position: .nan, duration: 100))
        XCTAssertFalse(ViewingProgressPolicy.canResume(position: 0, duration: 100))
    }

    func testEnglishOnlyTrackSelection() {
        XCTAssertTrue(PlaybackSubtitle(url: "track", label: "English", language: nil).isEnglish)
        XCTAssertTrue(PlaybackSubtitle(url: "track", label: "", language: "en-US").isEnglish)
        XCTAssertFalse(PlaybackSubtitle(url: "track", label: "French", language: "fr").isEnglish)
    }
}
