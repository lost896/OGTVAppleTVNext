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

    func testSeriesResumePrefersMostRecentUnfinishedEpisodeOverSeasonOne() throws {
        let parent = "tv:123"
        let episodes = try JSONDecoder().decode([EpisodeRecord].self, from: Data("""
        [{"episode_key":"tv:123:s1:e1","season":1,"episode":1},
         {"episode_key":"tv:123:s3:e7","season":3,"episode":7},
         {"episode_key":"tv:123:s2:e5","season":2,"episode":5},
         {"episode_key":"tv:123:s4:e1","season":4,"episode":1,"playable":false}]
        """.utf8))
        let history = [
            WatchHistoryEntry(contentKey: parent, episodeKey: "tv:123:s4:e1", positionSeconds: 20, durationSeconds: 100, completed: false),
            WatchHistoryEntry(contentKey: parent, episodeKey: "tv:123:s1:e1", positionSeconds: 100, durationSeconds: 100, completed: true),
            WatchHistoryEntry(contentKey: parent, episodeKey: "tv:123:s3:e7", positionSeconds: 50, durationSeconds: 100, completed: false),
            WatchHistoryEntry(contentKey: parent, episodeKey: "tv:123:s2:e5", positionSeconds: 60, durationSeconds: 100, completed: false)
        ]
        XCTAssertEqual(SeriesResumePolicy.latestUnfinished(in: history, episodes: episodes, parentKey: parent)?.id, "tv:123:s3:e7")
        XCTAssertNil(SeriesResumePolicy.latestUnfinished(in: Array(history.prefix(2)), episodes: episodes, parentKey: parent))
        XCTAssertNil(SeriesResumePolicy.latestUnfinished(in: history, episodes: episodes, parentKey: "tv:999"))
        XCTAssertEqual(SeriesResumePolicy.episode(for: history[2], in: episodes, parentKey: parent)?.episode, 7)
    }

    func testCoreHistoryWireFormatAndVeryEarlyRandomEpisode() throws {
        let episodes = try JSONDecoder().decode([EpisodeRecord].self, from: Data("""
        [{"season":1,"episode":1},{"season":3,"episode":1},{"season":6,"episode":21}]
        """.utf8))
        let history = try JSONDecoder().decode([WatchHistoryEntry].self, from: Data("""
        [{"content_key":"tv:123:s1:e1","parent_content_key":"tv:123","episode_key":"123:1:1","position_seconds":0,"duration_seconds":1,"completed":false},
         {"content_key":"tv:123:s3:e1","parent_content_key":"tv:123","episode_key":"123:3:1","position_seconds":0,"duration_seconds":1317.399,"completed":false},
         {"content_key":"tv:123:s6:e21","parent_content_key":"tv:123","episode_key":"123:6:21","position_seconds":3.7755,"duration_seconds":1336.626,"completed":false},
         {"content_key":"tv:456:s3:e1","parent_content_key":"tv:456","episode_key":"456:3:1","position_seconds":30,"duration_seconds":1317,"completed":false}]
        """.utf8))
        let filtered = history.filter { $0.seriesParentKey == "tv:123" }
        XCTAssertEqual(filtered.count, 3)
        XCTAssertFalse(filtered[0].unfinished)
        XCTAssertTrue(filtered[1].unfinished)
        XCTAssertEqual(SeriesResumePolicy.latestUnfinished(in: filtered, episodes: episodes, parentKey: "tv:123")?.id, "s3e1")
        XCTAssertEqual(SeriesResumePolicy.latestUnfinished(in: Array(filtered.dropFirst(2)), episodes: episodes, parentKey: "tv:123")?.id, "s6e21")
        XCTAssertNil(SeriesResumePolicy.episode(for: history[3], in: episodes, parentKey: "tv:123"))
    }

    func testEnglishOnlyTrackSelection() {
        XCTAssertTrue(PlaybackSubtitle(url: "track", label: "English", language: nil).isEnglish)
        XCTAssertTrue(PlaybackSubtitle(url: "track", label: "", language: "en-US").isEnglish)
        XCTAssertFalse(PlaybackSubtitle(url: "track", label: "French", language: "fr").isEnglish)
    }
}
