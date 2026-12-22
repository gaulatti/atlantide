import Foundation
import XCTest
@testable import AtlantideResilience

final class ChannelLibraryNowPlayingURLTests: XCTestCase {
    func testMissingFieldIsAbsent() throws {
        let json = #"{"id":"c","tvgName":"C","tvgLogo":null,"streamUrl":"https://stream.test/live","groupTitle":null,"medium":"radio"}"#
        XCTAssertNil(try JSONDecoder().decode(CelestiChannel.self, from: Data(json.utf8)).nowPlayingUrl)
    }
    private func decode(_ field: String) throws -> CelestiChannel {
        try JSONDecoder().decode(CelestiChannel.self, from: Data("{\"id\":\"c\",\"tvgName\":\"C\",\"tvgLogo\":null,\"streamUrl\":\"https://stream.test/live\",\"groupTitle\":null,\"medium\":\"radio\",\"nowPlayingUrl\":\(field)}".utf8))
    }
    func testAbsentNullInvalidAndNonHTTPValuesAreIgnored() throws {
        XCTAssertNil(try decode("null").nowPlayingUrl)
        XCTAssertNil(try decode("\"not a url\"").nowPlayingUrl)
        XCTAssertNil(try decode("\"file:///tmp/song.json\"").nowPlayingUrl)
    }
    func testHTTPAndHTTPSValuesAreAccepted() throws {
        XCTAssertEqual(try decode("\"https://radio.test/now-playing.json\"").nowPlayingUrl?.absoluteString, "https://radio.test/now-playing.json")
        XCTAssertEqual(try decode("\"http://radio.test/now-playing.json\"").nowPlayingUrl?.absoluteString, "http://radio.test/now-playing.json")
    }
}
