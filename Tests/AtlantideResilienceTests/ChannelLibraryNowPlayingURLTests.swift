import Foundation
import Testing
@testable import AtlantideResilience

private func decodeChannel(nowPlayingField: String?) throws -> CelestiChannel {
    let field = nowPlayingField.map { ",\"nowPlayingUrl\":\($0)" } ?? ""
    return try JSONDecoder().decode(
        CelestiChannel.self,
        from: Data(
            """
            {"id":"palazzo","tvgName":"Palazzo","tvgLogo":null,"streamUrl":"https://media.invalid/palazzo.m3u8","groupTitle":null,"medium":"television"\(field)}
            """.utf8
        )
    )
}

@Test func absentNowPlayingURLDecodesToNilAndKeepsTheChannel() throws {
    let channel = try decodeChannel(nowPlayingField: nil)

    #expect(channel.nowPlayingUrl == nil)
    #expect(channel.id == "palazzo")
    #expect(channel.medium == .television)
}

@Test func nullNowPlayingURLDecodesToNil() throws {
    let channel = try decodeChannel(nowPlayingField: "null")

    #expect(channel.nowPlayingUrl == nil)
}

@Test func httpsNowPlayingURLIsKept() throws {
    let channel = try decodeChannel(nowPlayingField: #""https://media.invalid/now-playing.json""#)

    #expect(channel.nowPlayingUrl == URL(string: "https://media.invalid/now-playing.json"))
}

@Test func httpNowPlayingURLIsKept() throws {
    let channel = try decodeChannel(nowPlayingField: #""http://media.invalid/now-playing.json""#)

    #expect(channel.nowPlayingUrl == URL(string: "http://media.invalid/now-playing.json"))
}

@Test func nonHTTPNowPlayingURLsDecodeToNil() throws {
    for value in [#""ftp://media.invalid/now-playing.json""#, #""file:///tmp/now-playing.json""#, #""not a url""#] {
        let channel = try decodeChannel(nowPlayingField: value)
        #expect(channel.nowPlayingUrl == nil, "expected nil for \(value)")
    }
}

@Test func nonStringNowPlayingURLDecodesToNilInsteadOfFailingTheChannel() throws {
    let channel = try decodeChannel(nowPlayingField: #"{"href":"https://media.invalid/now-playing.json"}"#)

    #expect(channel.nowPlayingUrl == nil)
    #expect(channel.id == "palazzo")
}
