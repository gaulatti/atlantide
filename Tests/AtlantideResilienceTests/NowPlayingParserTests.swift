import AVFoundation
import Foundation
import Testing
@testable import AtlantideResilience

private func icy(_ text: String) -> NowPlayingMetadataEntry {
    NowPlayingMetadataEntry(identifier: "icy/StreamTitle", commonKey: "title", stringValue: text)
}

private func frame(_ identifier: String, _ text: String?, description: String? = nil) -> NowPlayingMetadataEntry {
    NowPlayingMetadataEntry(identifier: identifier, stringValue: text, description: description)
}

@Suite("NowPlayingParser")
struct NowPlayingParserTests {
    @Test("ICY stream title splits on the first ' - ' into artist and title")
    func icySplitsOnFirstSeparator() {
        let parsed = NowPlayingParser.parse(entries: [icy("Artist - Song")])

        #expect(parsed == NowPlaying(title: "Song", artist: "Artist", album: nil, coverURL: nil, playbackId: nil))
    }

    @Test("ICY stream title keeps later separators in the title")
    func icyKeepsLaterSeparators() {
        let parsed = NowPlayingParser.parse(entries: [icy("A - B - C")])

        #expect(parsed?.artist == "A")
        #expect(parsed?.title == "B - C")
    }

    @Test("ICY stream title without a separator is only a title")
    func icyWithoutSeparatorIsTitle() {
        let parsed = NowPlayingParser.parse(entries: [icy("Just a title")])

        #expect(parsed == NowPlaying(title: "Just a title", artist: nil, album: nil, coverURL: nil, playbackId: nil))
    }

    @Test("Blank parts of an ICY title become nil")
    func blankIcyPartsBecomeNil() {
        #expect(NowPlayingParser.splitStreamTitle(" - Song").artist == nil)
        #expect(NowPlayingParser.splitStreamTitle(" - Song").title == "Song")
        #expect(NowPlayingParser.splitStreamTitle("Artist - ").artist == "Artist")
        #expect(NowPlayingParser.splitStreamTitle("Artist - ").title == nil)
    }

    @Test("Whitespace-only values are treated as absent")
    func blankValuesAreNil() {
        #expect(NowPlayingParser.parse(entries: [frame("id3/TIT2", "   \n")]) == nil)
        #expect(NowPlayingParser.parse(entries: [icy("   ")]) == nil)
    }

    @Test("No entries yields nil")
    func emptyYieldsNil() {
        #expect(NowPlayingParser.parse(entries: []) == nil)
    }

    @Test("ID3 frames fill every field")
    func id3FramesFillEveryField() {
        let parsed = NowPlayingParser.parse(entries: [
            frame("id3/TIT2", "Title"),
            frame("id3/TPE1", "Band"),
            frame("id3/TALB", "Record"),
            frame("id3/WXXX", "https://img.example.com/cover.jpg", description: "cover"),
            frame("id3/TXXX", "abc-123", description: "palazzo_playback_id"),
        ])

        #expect(parsed == NowPlaying(
            title: "Title",
            artist: "Band",
            album: "Record",
            coverURL: URL(string: "https://img.example.com/cover.jpg"),
            playbackId: "abc-123"
        ))
    }

    @Test("ID3 title and artist take priority over the ICY split")
    func id3OverridesIcy() {
        let parsed = NowPlayingParser.parse(entries: [
            icy("Stream - Guess"),
            frame("id3/TIT2", "Exact Title"),
            frame("id3/TPE1", "Exact Artist"),
        ])

        #expect(parsed?.title == "Exact Title")
        #expect(parsed?.artist == "Exact Artist")
    }

    @Test("Frames with other descriptions are ignored")
    func otherDescriptionsAreIgnored() {
        let parsed = NowPlayingParser.parse(entries: [
            frame("id3/WXXX", "https://img.example.com/other.jpg", description: "other"),
            frame("id3/TXXX", "xyz", description: "something_else"),
        ])

        #expect(parsed == nil)
    }

    @Test("A frame without a description is ignored")
    func missingDescriptionIsIgnored() {
        let parsed = NowPlayingParser.parse(entries: [
            frame("id3/WXXX", "https://img.example.com/cover.jpg"),
            frame("id3/TXXX", "abc-123"),
        ])

        #expect(parsed == nil)
    }

    @Test("Descriptions match case-insensitively")
    func descriptionsMatchCaseInsensitively() {
        let parsed = NowPlayingParser.parse(entries: [
            frame("id3/TXXX", "abc-123", description: "PALAZZO_PLAYBACK_ID"),
        ])

        #expect(parsed?.playbackId == "abc-123")
    }

    @Test("Common keys fill fields that no frame provides")
    func commonKeysFillGaps() {
        let parsed = NowPlayingParser.parse(entries: [
            NowPlayingMetadataEntry(identifier: "common/title", commonKey: "title", stringValue: "Common Title"),
            NowPlayingMetadataEntry(commonKey: "artist", stringValue: "Common Artist"),
            NowPlayingMetadataEntry(commonKey: "albumName", stringValue: "Common Album"),
            NowPlayingMetadataEntry(commonKey: "artwork", stringValue: "https://img.example.com/art.png"),
        ])

        #expect(parsed == NowPlaying(
            title: "Common Title",
            artist: "Common Artist",
            album: "Common Album",
            coverURL: URL(string: "https://img.example.com/art.png"),
            playbackId: nil
        ))
    }

    @Test("A common title on an ID3 frame is not split")
    func id3CommonTitleIsNotSplit() {
        let parsed = NowPlayingParser.parse(entries: [
            NowPlayingMetadataEntry(identifier: "id3/TIT2", commonKey: "title", stringValue: "A - B"),
        ])

        #expect(parsed?.title == "A - B")
        #expect(parsed?.artist == nil)
    }

    @Test("A progressive-stream title common key is split like ICY")
    func progressiveTitleIsSplit() {
        let parsed = NowPlayingParser.parse(entries: [
            NowPlayingMetadataEntry(commonKey: "title", stringValue: "Band - Tune"),
        ])

        #expect(parsed?.artist == "Band")
        #expect(parsed?.title == "Tune")
    }

    @Test("Artwork that is not a URL yields no cover")
    func nonURLArtworkIsNil() {
        let parsed = NowPlayingParser.parse(entries: [
            NowPlayingMetadataEntry(commonKey: "artwork", stringValue: "cover.jpg"),
            NowPlayingMetadataEntry(commonKey: "title", stringValue: "Song"),
        ])

        #expect(parsed?.coverURL == nil)
        #expect(parsed?.title == "Song")
    }

    @Test("Text falls back to the data value when there is no string value")
    func dataValueFallback() {
        let parsed = NowPlayingParser.parse(entries: [
            NowPlayingMetadataEntry(
                identifier: "id3/TXXX",
                dataValue: Data("abc-123\0".utf8),
                description: "palazzo_playback_id"
            ),
        ])

        #expect(parsed?.playbackId == "abc-123")
    }
}

private func metadataItem(
    _ identifier: AVMetadataIdentifier,
    _ value: any NSCopying & NSObjectProtocol,
    description: String? = nil
) -> AVMetadataItem {
    let item = AVMutableMetadataItem()
    item.identifier = identifier
    item.value = value
    if let description {
        item.extraAttributes = [.info: description]
    }
    return item
}

private func id3(_ key: String) -> AVMetadataIdentifier {
    AVMetadataIdentifier("id3/\(key)")
}

@Suite("NowPlayingParser with AVMetadataItem")
struct NowPlayingMetadataItemTests {
    @Test("An ICY item is read and split")
    func icyItem() async {
        let parsed = await NowPlayingParser.parse([
            metadataItem(.icyMetadataStreamTitle, "Band - Tune" as NSString),
        ])

        #expect(parsed == NowPlaying(title: "Tune", artist: "Band", album: nil, coverURL: nil, playbackId: nil))
    }

    @Test("ID3 items fill every field, with descriptions read from extra attributes")
    func id3Items() async {
        let parsed = await NowPlayingParser.parse([
            metadataItem(id3("TIT2"), "Title" as NSString),
            metadataItem(id3("TPE1"), "Band" as NSString),
            metadataItem(id3("TALB"), "Record" as NSString),
            metadataItem(id3("WXXX"), "https://img.example.com/cover.jpg" as NSString, description: "cover"),
            metadataItem(id3("TXXX"), "abc-123" as NSString, description: "palazzo_playback_id"),
        ])

        #expect(parsed == NowPlaying(
            title: "Title",
            artist: "Band",
            album: "Record",
            coverURL: URL(string: "https://img.example.com/cover.jpg"),
            playbackId: "abc-123"
        ))
    }

    @Test("A data-only item value is decoded")
    func dataItem() async {
        let parsed = await NowPlayingParser.parse([
            metadataItem(id3("TXXX"), Data("abc-123".utf8) as NSData, description: "palazzo_playback_id"),
        ])

        #expect(parsed?.playbackId == "abc-123")
    }
}

@MainActor
private final class Received {
    var streamTitles: [String?] = []
    var nowPlaying: [NowPlaying] = []

    func makeCollector() -> NowPlayingCollector {
        NowPlayingCollector(
            onStreamTitle: { self.streamTitles.append($0) },
            onNowPlaying: { self.nowPlaying.append($0) }
        )
    }
}

@MainActor
@Suite("NowPlayingCollector")
struct NowPlayingCollectorTests {
    @Test("A held collector stays the output's delegate")
    func outputKeepsDelegate() {
        let collector = autoreleasepool { Received().makeCollector() }

        #expect(collector.output.delegate === collector)
    }

    @Test("A song batch reports the stream title and now-playing")
    func songBatch() async {
        let received = Received()

        await received.makeCollector().collect([metadataItem(.icyMetadataStreamTitle, "Band - Tune" as NSString)])

        #expect(received.streamTitles == ["Band - Tune"])
        #expect(received.nowPlaying.map(\.title) == ["Tune"])
    }

    @Test("A batch of unrelated frames keeps the current song")
    func unrelatedBatch() async {
        let received = Received()
        let collector = received.makeCollector()
        await collector.collect([metadataItem(.icyMetadataStreamTitle, "Band - Tune" as NSString)])

        await collector.collect([metadataItem(id3("PRIV"), Data([1, 2, 3]) as NSData)])
        await collector.collect([])

        #expect(received.streamTitles == ["Band - Tune"])
        #expect(received.nowPlaying.map(\.title) == ["Tune"])
    }

    @Test("The delegate callback forwards the group's items", .timeLimit(.minutes(1)))
    func delegateCallback() async {
        let group = AVTimedMetadataGroup(
            items: [metadataItem(id3("TPE1"), "Band" as NSString)],
            timeRange: CMTimeRange(start: .zero, duration: .zero)
        )
        var collector: NowPlayingCollector?

        let parsed = await withCheckedContinuation { continuation in
            collector = NowPlayingCollector(onStreamTitle: { _ in }, onNowPlaying: { continuation.resume(returning: $0) })
            collector?.metadataOutput(collector!.output, didOutputTimedMetadataGroups: [group], from: nil)
        }

        #expect(parsed.artist == "Band")
    }
}
