import Foundation
import Testing
@testable import AtlantideResilience

@Test func absentNowPlayingURLDecodesAsNil() throws {
    let channel = try decodeChannel(nowPlayingField: nil)

    #expect(channel.nowPlayingUrl == nil)
    #expect(channel.id == "channel-1")
}

@Test func nullNowPlayingURLDecodesAsNil() throws {
    let channel = try decodeChannel(nowPlayingField: "null")

    #expect(channel.nowPlayingUrl == nil)
}

@Test func httpsAndHTTPNowPlayingURLsAreKept() throws {
    let https = try decodeChannel(nowPlayingField: #""https://device.example/now-playing.json""#)
    let http = try decodeChannel(nowPlayingField: #""http://device.example/now-playing.json""#)
    let uppercase = try decodeChannel(nowPlayingField: #""HTTPS://device.example/now-playing.json""#)

    #expect(https.nowPlayingUrl == URL(string: "https://device.example/now-playing.json"))
    #expect(http.nowPlayingUrl == URL(string: "http://device.example/now-playing.json"))
    #expect(uppercase.nowPlayingUrl == URL(string: "HTTPS://device.example/now-playing.json"))
}

@Test func nonHTTPNowPlayingURLsDecodeAsNil() throws {
    let ftp = try decodeChannel(nowPlayingField: #""ftp://device.example/now-playing.json""#)
    let file = try decodeChannel(nowPlayingField: #""file:///etc/now-playing.json""#)
    let script = try decodeChannel(nowPlayingField: #""javascript:alert(1)""#)
    let empty = try decodeChannel(nowPlayingField: #""""#)

    #expect(ftp.nowPlayingUrl == nil)
    #expect(file.nowPlayingUrl == nil)
    #expect(script.nowPlayingUrl == nil)
    #expect(empty.nowPlayingUrl == nil)
}

@Test func wrongTypeNowPlayingURLIsDroppedWithoutFailingTheChannel() throws {
    let channel = try decodeChannel(nowPlayingField: "42")

    #expect(channel.nowPlayingUrl == nil)
    #expect(channel.id == "channel-1")
    #expect(channel.streamUrl == "https://stream.example/live.m3u8")
    #expect(channel.medium == .television)
}

private func decodeChannel(nowPlayingField: String?) throws -> CelestiChannel {
    let field = nowPlayingField.map { ",\"nowPlayingUrl\":\($0)" } ?? ""
    let json = """
    {"id":"channel-1","tvgName":"News","streamUrl":"https://stream.example/live.m3u8","medium":"television"\(field)}
    """
    return try JSONDecoder().decode(CelestiChannel.self, from: Data(json.utf8))
}
