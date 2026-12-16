import Foundation
import Testing
@testable import AtlantideResilience

private func decodeChannel(nowPlayingField: String?) throws -> CelestiChannel {
    let field = nowPlayingField.map { ",\"nowPlayingUrl\":\($0)" } ?? ""
    let json = """
    {"id":"ch-1","tvgName":"Channel One","tvgLogo":null,"streamUrl":"https://media.invalid/one.m3u8","groupTitle":null,"medium":"automatic"\(field)}
    """
    return try JSONDecoder().decode(CelestiChannel.self, from: Data(json.utf8))
}

@Suite struct ChannelLibraryNowPlayingURLTests {
    @Test func absentNowPlayingURLDecodesAsNil() throws {
        let channel = try decodeChannel(nowPlayingField: nil)

        #expect(channel.nowPlayingUrl == nil)
        #expect(channel.streamUrl == "https://media.invalid/one.m3u8")
    }

    @Test func httpAndHTTPSNowPlayingURLsAreKept() throws {
        #expect(try decodeChannel(nowPlayingField: "\"https://media.invalid/now-playing.json\"").nowPlayingUrl
            == URL(string: "https://media.invalid/now-playing.json"))
        #expect(try decodeChannel(nowPlayingField: "\"http://192.0.2.10/now-playing.json\"").nowPlayingUrl
            == URL(string: "http://192.0.2.10/now-playing.json"))
    }

    @Test func nullAndNonHTTPSchemesDecodeAsNilWithoutFailingTheChannel() throws {
        #expect(try decodeChannel(nowPlayingField: "null").nowPlayingUrl == nil)
        #expect(try decodeChannel(nowPlayingField: "\"javascript:alert(1)\"").nowPlayingUrl == nil)
        #expect(try decodeChannel(nowPlayingField: "\"ftp://media.invalid/now-playing.json\"").nowPlayingUrl == nil)
    }

    @Test func nonStringNowPlayingURLDecodesAsNilWithoutFailingTheChannel() throws {
        let channel = try decodeChannel(nowPlayingField: "42")

        #expect(channel.nowPlayingUrl == nil)
        #expect(channel.id == "ch-1")
        #expect(channel.medium == .automatic)
    }
}
