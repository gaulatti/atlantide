import Foundation
import XCTest
@testable import AtlantideResilience

final class ChannelLibraryNowPlayingURLTests: XCTestCase {
    func testAbsentNowPlayingURLDecodesAsNil() throws {
        let channel = try decodeChannel(nowPlayingField: nil)

        XCTAssertNil(channel.nowPlayingUrl)
        XCTAssertEqual(channel.streamUrl, "https://media.invalid/one.m3u8")
    }

    func testHTTPSNowPlayingURLIsKept() throws {
        let channel = try decodeChannel(nowPlayingField: #""https://palazzo.invalid/now-playing/v1.json""#)

        XCTAssertEqual(channel.nowPlayingUrl, URL(string: "https://palazzo.invalid/now-playing/v1.json"))
    }

    func testHTTPNowPlayingURLIsKept() throws {
        let channel = try decodeChannel(nowPlayingField: #""http://palazzo.invalid/np.json""#)

        XCTAssertEqual(channel.nowPlayingUrl, URL(string: "http://palazzo.invalid/np.json"))
    }

    func testNullNowPlayingURLIsNilAndTheChannelStillDecodes() throws {
        let channel = try decodeChannel(nowPlayingField: "null")

        XCTAssertNil(channel.nowPlayingUrl)
        XCTAssertEqual(channel.id, "channel-one")
    }

    func testNonStringNowPlayingURLIsNilAndTheChannelStillDecodes() throws {
        let channel = try decodeChannel(nowPlayingField: "42")

        XCTAssertNil(channel.nowPlayingUrl)
        XCTAssertEqual(channel.id, "channel-one")
    }

    func testNonHTTPSchemesAreRejected() throws {
        for value in [
            #""ftp://palazzo.invalid/np.json""#,
            #""file:///private/np.json""#,
            #""javascript:alert(1)""#,
        ] {
            let channel = try decodeChannel(nowPlayingField: value)
            XCTAssertNil(channel.nowPlayingUrl, "expected nil for \(value)")
        }
    }

    func testMalformedNowPlayingURLIsNilAndTheChannelStillDecodes() throws {
        let channel = try decodeChannel(nowPlayingField: #""not a url""#)

        XCTAssertNil(channel.nowPlayingUrl)
        XCTAssertEqual(channel.medium, .television)
    }

    func testChannelWithoutTheFieldKeepsTheMemberwiseDefault() {
        let channel = CelestiChannel(
            id: "channel-two",
            tvgName: "Two",
            tvgLogo: nil,
            streamUrl: "https://media.invalid/two.m3u8",
            groupTitle: nil,
            medium: .radio
        )

        XCTAssertNil(channel.nowPlayingUrl)
    }

    /// Decodes one channel whose `nowPlayingUrl` is the given raw JSON value, or omitted when nil.
    private func decodeChannel(nowPlayingField: String?) throws -> CelestiChannel {
        let field = nowPlayingField.map { ",\"nowPlayingUrl\":\($0)" } ?? ""
        let json = """
        {"id":"channel-one","tvgName":"One","tvgLogo":null,"streamUrl":"https://media.invalid/one.m3u8","groupTitle":null,"medium":"television"\(field)}
        """
        return try JSONDecoder().decode(CelestiChannel.self, from: Data(json.utf8))
    }
}
