import Foundation
import Testing
@testable import AtlantideResilience

private func decodeChannel(extraField: String?) throws -> CelestiChannel {
    let extra = extraField.map { ",\($0)" } ?? ""
    let json = """
    {"id":"channel-1","tvgName":"News","tvgLogo":null,"streamUrl":"https://stream.example/news.m3u8","groupTitle":"News","medium":"television"\(extra)}
    """
    return try JSONDecoder().decode(CelestiChannel.self, from: Data(json.utf8))
}

@Test func httpsNowPlayingUrlIsKept() throws {
    let channel = try decodeChannel(extraField: #""nowPlayingUrl":"https://mattone.example/api/now-playing.json""#)

    #expect(channel.nowPlayingUrl == URL(string: "https://mattone.example/api/now-playing.json"))
    #expect(channel.tvgName == "News")
    #expect(channel.medium == .television)
}

@Test func httpNowPlayingUrlIsKept() throws {
    let channel = try decodeChannel(extraField: #""nowPlayingUrl":"http://192.0.2.10:8080/now-playing.json""#)

    #expect(channel.nowPlayingUrl == URL(string: "http://192.0.2.10:8080/now-playing.json"))
}

@Test func absentNowPlayingUrlDecodesAsNil() throws {
    let channel = try decodeChannel(extraField: nil)

    #expect(channel.nowPlayingUrl == nil)
    #expect(channel.streamUrl == "https://stream.example/news.m3u8")
}

@Test func nonHttpNowPlayingUrlIsDroppedWithoutFailingTheChannel() throws {
    let channel = try decodeChannel(extraField: #""nowPlayingUrl":"ftp://mattone.example/now-playing.json""#)

    #expect(channel.nowPlayingUrl == nil)
    #expect(channel.id == "channel-1")
}

@Test func schemelessNowPlayingUrlIsDropped() throws {
    let channel = try decodeChannel(extraField: #""nowPlayingUrl":"mattone.example/now-playing.json""#)

    #expect(channel.nowPlayingUrl == nil)
}

@Test func nonStringNowPlayingUrlIsDroppedWithoutFailingTheChannel() throws {
    let channel = try decodeChannel(extraField: #""nowPlayingUrl":42"#)

    #expect(channel.nowPlayingUrl == nil)
    #expect(channel.medium == .television)
}

@Test func nullNowPlayingUrlDecodesAsNil() throws {
    let channel = try decodeChannel(extraField: #""nowPlayingUrl":null"#)

    #expect(channel.nowPlayingUrl == nil)
}

@Test func memberwiseInitializerStillOmitsNowPlayingUrl() {
    let channel = CelestiChannel(
        id: "channel-2",
        tvgName: "Radio",
        tvgLogo: nil,
        streamUrl: "https://stream.example/radio.aac",
        groupTitle: nil,
        medium: .radio
    )

    #expect(channel.nowPlayingUrl == nil)
}
