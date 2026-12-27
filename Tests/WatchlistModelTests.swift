import XCTest
@testable import OGTVModels

final class WatchlistModelTests: XCTestCase {
    func testSavedTitleRoundTripKeepsCardFields() throws {
        let json = """
        {
          "content_key": "movie:42",
          "kind": "movie",
          "title": "Test Film",
          "year": 2024,
          "rating": 8.2,
          "genres": "Drama, Thriller",
          "overview": "A test.",
          "runtime": "1h 52m",
          "poster": "poster.jpg",
          "backdrop": "backdrop.jpg",
          "trailer_url": "https://example.com/trailer.m3u8"
        }
        """
        let original = try JSONDecoder().decode(MediaItem.self, from: Data(json.utf8))
        let saved = SavedTitle(item: original)
        let data = try JSONEncoder().encode([saved])
        let restored = try JSONDecoder().decode([SavedTitle].self, from: data)
        let item = MediaItem(saved: try XCTUnwrap(restored.first))

        XCTAssertEqual(item.contentKey, "movie:42")
        XCTAssertEqual(item.kind, "movie")
        XCTAssertEqual(item.title, "Test Film")
        XCTAssertEqual(item.year, 2024)
        XCTAssertEqual(item.rating, 8.2)
        XCTAssertEqual(item.genres, "Drama, Thriller")
        XCTAssertEqual(item.poster, "poster.jpg")
        XCTAssertEqual(item.backdrop, "backdrop.jpg")
        XCTAssertEqual(item.trailerURL, "https://example.com/trailer.m3u8")
        XCTAssertTrue(item.playable)
    }

    func testProfilesResponseDecodesServerShape() throws {
        let json = """
        {
          "count": 2,
          "profiles": [
            {"id": "chris", "name": "Chris"},
            {"id": "dad", "name": "Dad"}
          ],
          "results": [
            {"id": "chris", "name": "Chris"},
            {"id": "dad", "name": "Dad"}
          ]
        }
        """
        let response = try JSONDecoder().decode(ProfilesResponse.self, from: Data(json.utf8))
        XCTAssertEqual(response.profiles.map(\.id), ["chris", "dad"])
        XCTAssertEqual(response.profiles.map(\.name), ["Chris", "Dad"])
    }
}
