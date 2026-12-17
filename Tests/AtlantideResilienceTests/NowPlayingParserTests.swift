import AVFoundation
import Foundation
import Testing
@testable import AtlantideResilience

@Suite struct NowPlayingParserTests {
    /// In-memory metadata items. Nothing here touches the network, a database, a cache or a service.
    private func metadataItem(
        identifier: String? = nil,
        commonKey: AVMetadataKey? = nil,
        key: String? = nil,
        value: String?,
        info: String? = nil
    ) -> AVMetadataItem {
        let item = AVMutableMetadataItem()
        // commonKey is derived from the key space and key; a mutable item has no setter for it.
        if let commonKey {
            item.keySpace = .common
            item.key = NSString(string: commonKey.rawValue)
        }
        // Setting the identifier replaces the key with the frame id, so it comes before an explicit key.
        if let identifier {
            item.identifier = AVMetadataIdentifier(rawValue: identifier)
        }
        if let key {
            item.key = NSString(string: key)
        }
        item.value = value.map { NSString(string: $0) }
        if let info {
            item.extraAttributes = [AVMetadataExtraAttributeKey.info: info]
        }
        return item
    }

    private func icy(_ value: String?) -> AVMetadataItem {
        metadataItem(identifier: "icy/StreamTitle", value: value)
    }

    private func id3(_ identifier: String, _ value: String?) -> AVMetadataItem {
        metadataItem(identifier: identifier, value: value)
    }

    @Test func icyStreamTitleWithSeparatorIsSplitIntoArtistAndTitle() async {
        let result = await NowPlayingParser.parse([icy("Artist Name - Song Title")])

        #expect(result.nowPlaying == NowPlaying(title: "Song Title", artist: "Artist Name"))
    }

    @Test func icyStreamTitleWithoutSeparatorIsTheTitleOnly() async {
        let result = await NowPlayingParser.parse([icy("Just A Title")])

        #expect(result.nowPlaying == NowPlaying(title: "Just A Title", artist: nil))
    }

    @Test func icyStreamTitleSplitsOnlyOnTheFirstSeparator() async {
        let result = await NowPlayingParser.parse([icy("A - B - C")])

        #expect(result.nowPlaying?.artist == "A")
        #expect(result.nowPlaying?.title == "B - C")
    }

    @Test func id3TitleIsNotSplitOnSeparator() async {
        let result = await NowPlayingParser.parse([id3("id3/TIT2", "Part - One")])

        #expect(result.nowPlaying == NowPlaying(title: "Part - One", artist: nil))
    }

    @Test func id3ArtistAlbumAndTitleAreRead() async {
        let result = await NowPlayingParser.parse([
            id3("id3/TIT2", "Song"),
            id3("id3/TPE1", "Band"),
            id3("id3/TALB", "Record"),
        ])

        #expect(result.nowPlaying == NowPlaying(title: "Song", artist: "Band", album: "Record"))
    }

    @Test func id3CoverFrameDescriptionIsReadFromInfoAttribute() async {
        let result = await NowPlayingParser.parse([
            metadataItem(identifier: "id3/WXXX", value: "https://example.com/art.png", info: "cover"),
        ])

        #expect(result.nowPlaying?.coverURL == URL(string: "https://example.com/art.png"))
    }

    @Test func id3CoverFrameWithOtherDescriptionIsIgnored() async {
        let result = await NowPlayingParser.parse([
            metadataItem(identifier: "id3/WXXX", value: "https://example.com/home", info: "homepage"),
        ])

        #expect(result.nowPlaying == nil)
    }

    @Test func id3PlaybackFrameWithPalazzoDescriptionIsThePlaybackId() async {
        let result = await NowPlayingParser.parse([
            metadataItem(identifier: "id3/TXXX", value: "pb-123", info: "palazzo_playback_id"),
        ])

        #expect(result.nowPlaying == NowPlaying(playbackId: "pb-123"))
    }

    @Test func id3PlaybackFrameWithOtherDescriptionIsIgnored() async {
        let result = await NowPlayingParser.parse([
            metadataItem(identifier: "id3/TXXX", value: "pb-123", info: "other"),
        ])

        #expect(result.nowPlaying == nil)
    }

    @Test func commonKeysTitleArtistAlbumAndArtworkAreRead() async {
        let result = await NowPlayingParser.parse([
            metadataItem(commonKey: .commonKeyTitle, value: "Common Title"),
            metadataItem(commonKey: .commonKeyArtist, value: "Common Artist"),
            metadataItem(commonKey: .commonKeyAlbumName, value: "Common Album"),
            metadataItem(commonKey: .commonKeyArtwork, value: "https://example.com/artwork.jpg"),
        ])

        #expect(result.nowPlaying == NowPlaying(
            title: "Common Title",
            artist: "Common Artist",
            album: "Common Album",
            coverURL: URL(string: "https://example.com/artwork.jpg")
        ))
    }

    @Test func commonKeyTitleWithSeparatorIsSplitLikeIcy() async {
        let result = await NowPlayingParser.parse([
            metadataItem(commonKey: .commonKeyTitle, value: "Band - Tune"),
        ])

        #expect(result.nowPlaying == NowPlaying(title: "Tune", artist: "Band"))
    }

    @Test func blankValuesBecomeNil() async {
        let result = await NowPlayingParser.parse([
            id3("id3/TPE1", "   "),
            id3("id3/TALB", ""),
            id3("id3/TIT2", "  "),
            metadataItem(identifier: "id3/TXXX", value: " ", info: "palazzo_playback_id"),
        ])

        #expect(result.nowPlaying == nil)
    }

    @Test func blankIcySeparatorSidesBecomeNil() async {
        let result = await NowPlayingParser.parse([icy(" - Only Title")])

        #expect(result.nowPlaying == NowPlaying(title: "Only Title", artist: nil))
    }

    @Test func firstNonNilValueWinsPerField() async {
        let result = await NowPlayingParser.parse([
            icy("First - Earlier"),
            id3("id3/TIT2", "Later Title"),
            id3("id3/TPE1", "Band"),
            id3("id3/TPE1", "Other Band"),
        ])

        #expect(result.nowPlaying == NowPlaying(title: "Earlier", artist: "First"))
    }

    @Test func blankFirstValueDoesNotBlockLaterValue() async {
        let result = await NowPlayingParser.parse([
            id3("id3/TPE1", " "),
            id3("id3/TPE1", "Band"),
        ])

        #expect(result.nowPlaying?.artist == "Band")
    }

    @Test func streamTitleKeepsTheFirstRawTitleString() async {
        let result = await NowPlayingParser.parse([
            id3("id3/TPE1", "Band"),
            icy("Artist - Song"),
            metadataItem(commonKey: .commonKeyTitle, value: "Other"),
        ])

        // The first non-nil artist wins, so the earlier TPE1 "Band" holds the artist field.
        #expect(result.streamTitle == "Artist - Song")
        #expect(result.nowPlaying == NowPlaying(title: "Song", artist: "Band"))
    }

    @Test func streamTitleIsNilWhenNoTitleItemMatches() async {
        let result = await NowPlayingParser.parse([id3("id3/TPE1", "Band")])

        #expect(result.streamTitle == nil)
        #expect(result.nowPlaying == NowPlaying(artist: "Band"))
    }

    @Test func noItemsGivesNoNowPlayingAndNoStreamTitle() async {
        let result = await NowPlayingParser.parse([])

        #expect(result == NowPlayingParseResult(nowPlaying: nil, streamTitle: nil))
    }

    @Test func id3FrameDescriptionFallsBackToTheItemKey() async {
        let item = metadataItem(identifier: "id3/TXXX", key: "TXXX", value: "pb-123")
        #expect(await NowPlayingParser.parse([item]).nowPlaying == nil)

        // A mutable item derives its identifier from the key, so the override restores the frame id.
        let described = KeyedMetadataItem(frame: "id3/TXXX", key: "palazzo_playback_id", value: "pb-123")
        #expect(await NowPlayingParser.parse([described]).nowPlaying == NowPlaying(playbackId: "pb-123"))
    }

    private final class KeyedMetadataItem: AVMutableMetadataItem, @unchecked Sendable {
        private var frame = ""
        private var frameKey = ""

        convenience init(frame: String, key: String, value: String) {
            self.init()
            self.frame = frame
            frameKey = key
            self.value = NSString(string: value)
        }

        override var identifier: AVMetadataIdentifier? {
            get { AVMetadataIdentifier(rawValue: frame) }
            set {}
        }

        override var key: (any NSCopying & NSObjectProtocol)? {
            get { NSString(string: frameKey) }
            set {}
        }
    }

    @Test func matchedBatchWithBlankValuesClearsPreviousNowPlaying() async {
        var streamTitle: String? = "Band - Tune"
        var nowPlaying: NowPlaying? = NowPlaying(title: "Tune", artist: "Band")

        await NowPlayingParser.parse([icy("")]).apply(streamTitle: &streamTitle, nowPlaying: &nowPlaying)

        #expect(streamTitle == "")
        #expect(nowPlaying == nil)
    }

    @Test func batchThatMatchesNothingLeavesTheFieldsAlone() {
        var streamTitle: String? = "Band - Tune"
        var nowPlaying: NowPlaying? = NowPlaying(title: "Tune")

        NowPlayingParseResult().apply(streamTitle: &streamTitle, nowPlaying: &nowPlaying)

        #expect(streamTitle == "Band - Tune")
        #expect(nowPlaying == NowPlaying(title: "Tune"))
    }

    @Test func batchWithoutATitleKeepsTheStreamTitle() {
        var streamTitle: String? = "Old"
        var nowPlaying: NowPlaying?

        NowPlayingParseResult(nowPlaying: NowPlaying(artist: "Band")).apply(streamTitle: &streamTitle, nowPlaying: &nowPlaying)

        #expect(streamTitle == "Old")
        #expect(nowPlaying == NowPlaying(artist: "Band"))
    }

    /// An item over an empty in-memory composition: no file or network is opened.
    @MainActor
    private func emptyPlayerItem() -> AVPlayerItem {
        AVPlayerItem(asset: AVMutableComposition())
    }

    @MainActor
    private func metadataOutput(of item: AVPlayerItem) throws -> AVPlayerItemMetadataOutput {
        try #require(item.outputs.compactMap { $0 as? AVPlayerItemMetadataOutput }.first)
    }

    /// Delivers a batch the way AVFoundation does and waits for the parse it starts.
    @MainActor
    private func deliver(_ items: [AVMetadataItem], to delegate: NowPlayingMetadataDelegate, from output: AVPlayerItemMetadataOutput) async {
        let group = AVTimedMetadataGroup(items: items, timeRange: CMTimeRange(start: .zero, duration: .invalid))
        delegate.metadataOutput(output, didOutputTimedMetadataGroups: [group], from: nil)
        await delegate.latestParse?.value
    }

    @MainActor
    private final class Results {
        var values: [NowPlayingParseResult] = []
    }

    @MainActor
    @Test func readerKeepsTheDelegateAliveAndDeliversItsResult() async throws {
        let reader = NowPlayingMetadataReader()
        let item = emptyPlayerItem()
        let results = Results()

        reader.attach(to: item) { results.values.append($0) }

        let output = try metadataOutput(of: item)
        let delegate = try #require(output.delegate as? NowPlayingMetadataDelegate)
        await deliver([icy("Band - Tune")], to: delegate, from: output)

        #expect(results.values.map(\.streamTitle) == ["Band - Tune"])
        withExtendedLifetime(reader) {}
    }

    @MainActor
    @Test func delegateOfAReplacedItemDeliversNothing() async throws {
        let reader = NowPlayingMetadataReader()
        let first = emptyPlayerItem()
        let results = Results()
        reader.attach(to: first) { results.values.append($0) }
        let output = try metadataOutput(of: first)
        let stale = try #require(output.delegate as? NowPlayingMetadataDelegate)

        reader.attach(to: emptyPlayerItem()) { results.values.append($0) }
        await deliver([icy("Old - Song")], to: stale, from: output)

        #expect(results.values.isEmpty)
        withExtendedLifetime(reader) {}
    }

    @MainActor
    @Test func detachDropsAResultStillBeingParsed() async throws {
        let reader = NowPlayingMetadataReader()
        let item = emptyPlayerItem()
        let results = Results()
        reader.attach(to: item) { results.values.append($0) }
        let output = try metadataOutput(of: item)
        let delegate = try #require(output.delegate as? NowPlayingMetadataDelegate)
        let group = AVTimedMetadataGroup(items: [icy("Old - Song")], timeRange: CMTimeRange(start: .zero, duration: .invalid))

        // The parse cannot run until this test suspends, so detach lands while it is pending.
        delegate.metadataOutput(output, didOutputTimedMetadataGroups: [group], from: nil)
        reader.detach()
        await delegate.latestParse?.value

        #expect(results.values.isEmpty)
    }

    @Test func nilMatchedTitleClearsPreviousTitle() async {
        var title: String? = "Old"
        var playing: NowPlaying? = NowPlaying(title: "Old")
        await NowPlayingParser.parse([icy(nil)]).apply(streamTitle: &title, nowPlaying: &playing)
        #expect(title == nil)
        #expect(playing == nil)
    }

    @Test func blankRecognizedArtistClearsPreviousPlaying() async {
        var title: String? = "Old"
        var playing: NowPlaying? = NowPlaying(artist: "Old")
        await NowPlayingParser.parse([id3("id3/TPE1", " ")]).apply(streamTitle: &title, nowPlaying: &playing)
        #expect(title == "Old")
        #expect(playing == nil)
    }

    @MainActor
    @Test func newerBatchSupersedesPendingBatch() async {
        let results = Results()
        let delegate = NowPlayingMetadataDelegate { results.values.append($0) }
        let output = AVPlayerItemMetadataOutput(identifiers: nil)
        let range = CMTimeRange(start: .zero, duration: .invalid)
        delegate.metadataOutput(output, didOutputTimedMetadataGroups: [AVTimedMetadataGroup(items: [icy("Old")], timeRange: range)], from: nil)
        let old = delegate.latestParse
        delegate.metadataOutput(output, didOutputTimedMetadataGroups: [AVTimedMetadataGroup(items: [icy("New")], timeRange: range)], from: nil)
        await old?.value
        await delegate.latestParse?.value
        #expect(results.values.map(\.streamTitle) == ["New"])
    }

    @MainActor
    @Test func unrelatedBatchesDoNotDiscardAPendingTitle() async {
        let results = Results()
        var streamTitle: String? = "Previous"
        var nowPlaying: NowPlaying? = NowPlaying(title: "Previous")
        let delegate = NowPlayingMetadataDelegate {
            results.values.append($0)
            $0.apply(streamTitle: &streamTitle, nowPlaying: &nowPlaying)
        }
        let output = AVPlayerItemMetadataOutput(identifiers: nil)
        let range = CMTimeRange(start: .zero, duration: .invalid)
        delegate.metadataOutput(output, didOutputTimedMetadataGroups: [AVTimedMetadataGroup(items: [icy("Band - Tune")], timeRange: range)], from: nil)
        let titleParse = delegate.latestParse
        // Both batches arrive before the title task can run. Neither an unknown identifier nor
        // a recognized frame with an unrelated description may suppress the pending title.
        delegate.metadataOutput(output, didOutputTimedMetadataGroups: [AVTimedMetadataGroup(items: [id3("id3/COMM", "Comment")], timeRange: range)], from: nil)
        let commentParse = delegate.latestParse
        delegate.metadataOutput(output, didOutputTimedMetadataGroups: [AVTimedMetadataGroup(items: [metadataItem(identifier: "id3/WXXX", value: "https://example.com", info: "homepage")], timeRange: range)], from: nil)
        await titleParse?.value
        await commentParse?.value
        await delegate.latestParse?.value

        #expect(results.values.map(\.streamTitle) == ["Band - Tune"])
        #expect(streamTitle == "Band - Tune")
        #expect(nowPlaying == NowPlaying(title: "Tune", artist: "Band"))
    }
}
