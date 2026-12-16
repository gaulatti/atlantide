import AVFoundation
import CoreMedia
import Foundation
import Testing
@testable import AtlantideResilience

private func icy(_ text: String) -> NowPlayingMetadataItem {
    NowPlayingMetadataItem(identifier: "icy/StreamTitle", stringValue: text)
}

private func commonTitle(_ text: String) -> NowPlayingMetadataItem {
    NowPlayingMetadataItem(commonKey: "title", stringValue: text)
}

private func id3(_ identifier: String, _ text: String) -> NowPlayingMetadataItem {
    NowPlayingMetadataItem(identifier: identifier, stringValue: text)
}

private func userFrame(_ identifier: String, description: String, value: String) -> NowPlayingMetadataItem {
    NowPlayingMetadataItem(identifier: identifier, frameDescription: description, stringValue: value)
}

@Test func icyStreamTitleSplitsOnTheFirstSeparator() {
    let result = NowPlayingParser.parse([icy("Artist Name - Song - Remix")])
    #expect(result == NowPlaying(title: "Song - Remix", artist: "Artist Name"))
}

@Test func icyTitleWithoutSeparatorStaysWholeAsTheTitle() {
    let result = NowPlayingParser.parse([icy("Station Ident")])
    #expect(result == NowPlaying(title: "Station Ident"))
}

@Test func icySeparatorWithAnEmptySideKeepsTheWholeTextAsTitle() {
    #expect(NowPlayingParser.parse([icy("Artist - ")]) == NowPlaying(title: "Artist -"))
    #expect(NowPlayingParser.parse([icy(" - Song")]) == NowPlaying(title: "- Song"))
}

@Test func progressiveTitleCommonKeyIsSplitLikeIcy() {
    let result = NowPlayingParser.parse([commonTitle("Band - Track")])
    #expect(result == NowPlaying(title: "Track", artist: "Band"))
}

@Test func id3TitleIsNotSplitOnTheSeparator() {
    let result = NowPlayingParser.parse([id3("id3/TIT2", "Artist - Song")])
    #expect(result == NowPlaying(title: "Artist - Song"))
}

@Test func id3FramesFillEveryField() {
    let items = [
        id3("id3/TIT2", "Song"),
        id3("id3/TPE1", "Singer"),
        id3("id3/TALB", "Album"),
        userFrame("id3/WXXX", description: "cover", value: "https://img.example/cover.jpg"),
        userFrame("id3/TXXX", description: "palazzo_playback_id", value: "pb-123"),
    ]
    let result = NowPlayingParser.parse(items)
    #expect(result == NowPlaying(
        title: "Song",
        artist: "Singer",
        album: "Album",
        coverURL: URL(string: "https://img.example/cover.jpg"),
        playbackId: "pb-123"
    ))
}

@Test func id3TitleWinsOverIcyTitle() {
    let result = NowPlayingParser.parse([icy("Icy Artist - Icy Song"), id3("id3/TIT2", "Id3 Song")])
    #expect(result == NowPlaying(title: "Id3 Song", artist: "Icy Artist"))
}

@Test func id3ArtistWinsOverIcySplitArtist() {
    let result = NowPlayingParser.parse([icy("Icy Artist - Song"), id3("id3/TPE1", "Id3 Artist")])
    #expect(result == NowPlaying(title: "Song", artist: "Id3 Artist"))
}

@Test func commonKeysFillArtistAlbumAndArtworkWhenNoIdentifierMatches() {
    let items = [
        NowPlayingMetadataItem(commonKey: "title", stringValue: "Song"),
        NowPlayingMetadataItem(commonKey: "artist", stringValue: "Singer"),
        NowPlayingMetadataItem(commonKey: "albumName", stringValue: "Album"),
        NowPlayingMetadataItem(commonKey: "artwork", stringValue: "https://img.example/art.png"),
    ]
    let result = NowPlayingParser.parse(items)
    #expect(result == NowPlaying(
        title: "Song",
        artist: "Singer",
        album: "Album",
        coverURL: URL(string: "https://img.example/art.png")
    ))
}

@Test func wxxxCoverFrameWinsOverCommonArtwork() {
    let items = [
        NowPlayingMetadataItem(commonKey: "artwork", stringValue: "https://img.example/common.png"),
        userFrame("id3/WXXX", description: "cover", value: "https://img.example/frame.png"),
    ]
    #expect(NowPlayingParser.parse(items)?.coverURL == URL(string: "https://img.example/frame.png"))
}

@Test func userFramesWithOtherDescriptionsAreIgnored() {
    let items = [
        userFrame("id3/WXXX", description: "artist_site", value: "https://example.com"),
        userFrame("id3/TXXX", description: "replaygain_track_gain", value: "-6 dB"),
    ]
    #expect(NowPlayingParser.parse(items) == nil)
}

@Test func blankValuesAreIgnoredAndDoNotHideALaterMatch() {
    let items = [
        id3("id3/TIT2", "   "),
        id3("id3/TIT2", "\n"),
        id3("id3/TIT2", "  Real Song  "),
    ]
    #expect(NowPlayingParser.parse(items) == NowPlaying(title: "Real Song"))
}

@Test func blankArtworkGivesNoCoverURL() {
    let items = [NowPlayingMetadataItem(commonKey: "artwork", stringValue: "")]
    #expect(NowPlayingParser.parse(items) == nil)
}

@Test func itemsWithoutAnyReadableFieldGiveNil() {
    #expect(NowPlayingParser.parse([]) == nil)
    #expect(NowPlayingParser.parse([NowPlayingMetadataItem(identifier: "mdta/other", stringValue: "x")]) == nil)
    #expect(NowPlayingParser.parse([NowPlayingMetadataItem(identifier: "icy/StreamTitle")]) == nil)
}

@Test func commonTitleActsAsIcyTitleWhenNoId3TitleFrameIsPresent() {
    // A common title is ICY-style only when the stream has no ID3 title frame.
    let result = NowPlayingParser.parse([commonTitle("Plain Title"), id3("id3/TPE1", "Singer")])
    #expect(result == NowPlaying(title: "Plain Title", artist: "Singer"))
}

// `read` over `AVTimedMetadataGroup` items. The items are in-memory `AVMutableMetadataItem`s: no
// player, stream, network or file is involved.

private func avItem(_ identifier: String, _ value: String, description: String? = nil) -> AVMutableMetadataItem {
    let item = AVMutableMetadataItem()
    item.identifier = AVMetadataIdentifier(rawValue: identifier)
    item.value = value as NSString
    if let description {
        item.extraAttributes = [AVMetadataExtraAttributeKey(rawValue: "info"): description]
    }
    return item
}

private func group(_ items: [AVMetadataItem]) -> AVTimedMetadataGroup {
    AVTimedMetadataGroup(items: items, timeRange: CMTimeRange(start: .zero, duration: .invalid))
}

@Test func readSplitsAnIcyStreamTitleFromTimedMetadata() async {
    let result = await NowPlayingParser.read([group([avItem("icy/StreamTitle", "Band - Track")])])
    #expect(result?.title == "Track")
    #expect(result?.artist == "Band")
}

@Test func readTakesUserFrameDescriptionsFromExtraAttributesAcrossGroups() async {
    let result = await NowPlayingParser.read([
        group([avItem("id3/TIT2", "Song")]),
        group([
            avItem("id3/WXXX", "https://img.example/cover.jpg", description: "cover"),
            avItem("id3/TXXX", "pb-123", description: "palazzo_playback_id"),
            avItem("id3/TXXX", "-6 dB", description: "replaygain_track_gain"),
        ]),
    ])
    #expect(result?.title == "Song")
    #expect(result?.coverURL == URL(string: "https://img.example/cover.jpg"))
    #expect(result?.playbackId == "pb-123")
}

@Test func readOfNoGroupsGivesNil() async {
    #expect(await NowPlayingParser.read([]) == nil)
}
