import AVFoundation
import Foundation

/// What is playing on a live stream right now. Every field is optional: a stream may carry only some
/// of them, and a blank value is stored as nil.
nonisolated struct NowPlaying: Equatable, Sendable {
    var title: String?
    var artist: String?
    var album: String?
    var coverURL: URL?
    var playbackId: String?

    /// Each metadata group may carry only some fields, so a group for the same song is overlaid on
    /// what is known. A group whose title, artist or playback id contradicts the known one starts a
    /// new song: nothing of the previous song is kept.
    func overlaying(_ newer: NowPlaying) -> NowPlaying {
        if isContradicted(by: newer) {
            return newer
        }
        return NowPlaying(
            title: newer.title ?? title,
            artist: newer.artist ?? artist,
            album: newer.album ?? album,
            coverURL: newer.coverURL ?? coverURL,
            playbackId: newer.playbackId ?? playbackId
        )
    }

    /// Whether `newer` belongs to another song than this value.
    func isContradicted(by newer: NowPlaying) -> Bool {
        Self.differ(title, newer.title)
            || Self.differ(artist, newer.artist)
            || Self.differ(playbackId, newer.playbackId)
    }

    /// Merges the channel's now-playing document into the stream's values. The document wins album
    /// and cover; the stream keeps title, artist and playback id, and the document fills their gaps.
    /// A document that names another playback id describes another song and is ignored.
    func merging(_ document: NowPlayingDocument?) -> NowPlaying {
        guard let document else { return self }
        let fromDocument = document.nowPlaying
        guard !Self.differ(playbackId, fromDocument.playbackId) else { return self }
        return NowPlaying(
            title: title ?? fromDocument.title,
            artist: artist ?? fromDocument.artist,
            album: fromDocument.album ?? album,
            coverURL: fromDocument.coverURL ?? coverURL,
            playbackId: playbackId ?? fromDocument.playbackId
        )
    }

    private static func differ(_ known: String?, _ newer: String?) -> Bool {
        guard let known, let newer else { return false }
        return known != newer
    }
}

/// The Palazzo now-playing document, schema v1. Every field is optional and unknown keys are ignored.
nonisolated struct NowPlayingDocument: Decodable, Equatable, Sendable {
    static let supportedVersion = 1

    var version: Int?
    var title: String?
    var artist: String?
    var album: String?
    var coverUrl: String?
    var playbackId: String?

    /// The document's values, with blank text and a non-http(s) cover left out.
    var nowPlaying: NowPlaying {
        NowPlaying(
            title: Self.nonBlank(title),
            artist: Self.nonBlank(artist),
            album: Self.nonBlank(album),
            coverURL: Self.nonBlank(coverUrl).flatMap(Self.webURL),
            playbackId: Self.nonBlank(playbackId)
        )
    }

    private static func nonBlank(_ text: String?) -> String? {
        guard let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }

    private static func webURL(_ text: String) -> URL? {
        guard let url = URL(string: text),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else {
            return nil
        }
        return url
    }
}

/// Follows the timed metadata of one player item.
///
/// The metadata output holds its delegate weakly, so the owner must keep the session for as long as
/// the item plays, and call `invalidate()` when it stops. Results are applied in the order in which
/// the groups arrived, and none is applied once the session is invalidated. When the stream's values
/// change, the channel's now-playing document is fetched and merged into them.
@MainActor
final class NowPlayingSession: NSObject, AVPlayerItemMetadataOutputPushDelegate {
    /// Add this to the player item.
    let output = AVPlayerItemMetadataOutput(identifiers: nil)

    /// The raw stream title, from the first title item of a group.
    private let onTitle: (String?) -> Void
    private let onNowPlaying: (NowPlaying) -> Void
    private let documentURL: URL?
    private let client: NowPlayingClient
    /// The stream's own values, without the document's.
    private var known = NowPlaying()
    private var document: NowPlayingDocument?
    private var pending: Task<Void, Never>?
    private var lookup: Task<Void, Never>?
    private var isActive = true

    init(
        documentURL: URL? = nil,
        client: NowPlayingClient,
        onTitle: @escaping (String?) -> Void,
        onNowPlaying: @escaping (NowPlaying) -> Void
    ) {
        self.documentURL = documentURL
        self.client = client
        self.onTitle = onTitle
        self.onNowPlaying = onNowPlaying
        super.init()
        output.setDelegate(self, queue: DispatchQueue.main)
    }

    nonisolated func metadataOutput(
        _ output: AVPlayerItemMetadataOutput,
        didOutputTimedMetadataGroups groups: [AVTimedMetadataGroup],
        from playerItemTrack: AVPlayerItemTrack?
    ) {
        nonisolated(unsafe) let items = groups.flatMap(\.items)
        // The delegate queue is the main queue.
        MainActor.assumeIsolated {
            receive(items)
        }
    }

    func receive(_ items: [AVMetadataItem]) {
        guard isActive, !items.isEmpty else { return }
        let previous = pending
        nonisolated(unsafe) let items = items
        pending = Task {
            await previous?.value
            await apply(items)
        }
    }

    /// Returns once every group received so far, and the document lookup it started, has been handled.
    func drain() async {
        await pending?.value
        await lookup?.value
    }

    func invalidate() {
        isActive = false
        pending = nil
        lookup?.cancel()
        lookup = nil
    }

    private func apply(_ items: [AVMetadataItem]) async {
        nonisolated(unsafe) let items = items
        let titleItem = items.first { item in
            item.commonKey?.rawValue == "title" ||
            item.identifier?.rawValue.localizedCaseInsensitiveContains("title") == true
        }
        if let titleItem {
            nonisolated(unsafe) let titleItem = titleItem
            let title = try? await titleItem.load(.stringValue)
            guard isActive else { return }
            onTitle(title)
        }
        let parsed = await NowPlayingParser.parse(items)
        guard isActive, parsed != NowPlaying() else { return }
        let previous = known
        if previous.isContradicted(by: parsed) {
            document = nil
        }
        known = previous.overlaying(parsed)
        onNowPlaying(known.merging(document))
        if known != previous {
            fetchDocument()
        }
    }

    /// Runs beside the metadata queue, so a slow server never delays the stream's own values.
    private func fetchDocument() {
        lookup?.cancel()
        guard let documentURL else { return }
        lookup = Task {
            let fetched = await client.document(at: documentURL)
            guard isActive, !Task.isCancelled, let fetched else { return }
            document = fetched
            onNowPlaying(known.merging(fetched))
        }
    }
}
