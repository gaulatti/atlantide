import Combine
import Foundation

/// Owns the now-playing subscription for the live channel on screen (gaulatti/atlantide#45). The app model
/// reports the selected channel, its playback state and the channel's exit; nothing else reaches the network.
@MainActor
final class NowPlayingController: ObservableObject {
    @Published private(set) var details: NowPlayingDetails?

    private let transport: any NowPlayingTransport
    private let pollInterval: Duration
    private let pause: @Sendable (Duration) async throws -> Void
    private var channelID: String?
    private var nowPlayingURL: URL?
    private var session: NowPlayingDocumentSession?
    private var playing = false

    init(
        transport: any NowPlayingTransport = URLSessionNowPlayingTransport(),
        pollInterval: Duration = .seconds(10),
        pause: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.transport = transport
        self.pollInterval = pollInterval
        self.pause = pause
    }

    /// The selected channel changed. A channel without a `nowPlayingUrl` makes no request at all.
    func select(channelID: String, nowPlayingURL: URL?) {
        guard channelID != self.channelID || nowPlayingURL != self.nowPlayingURL else { return }
        stop()
        self.channelID = channelID
        self.nowPlayingURL = nowPlayingURL
        guard let nowPlayingURL else { return }
        let session = NowPlayingDocumentSession(
            documentURL: nowPlayingURL,
            transport: transport,
            pollInterval: pollInterval,
            pause: pause
        ) { [weak self] document in
            self?.receive(document)
        }
        self.session = session
        session.start()
    }

    /// The playback state of the selected channel. Polling runs only while it is playing.
    func setPlaying(_ playing: Bool) {
        self.playing = playing
        session?.setPlaying(playing)
    }

    /// The live channel's playback state: `stopped` ends the subscription, `playing` lets the polling fallback run.
    func playbackChanged(_ state: ChannelViewingPlaybackState) {
        if state == .stopped {
            stop()
        } else {
            setPlaying(state == .playing)
        }
    }

    /// The live channel left the screen: cancel the subscription and clear what it supplied.
    func stop() {
        session?.stop()
        session = nil
        channelID = nil
        nowPlayingURL = nil
        playing = false
        details = nil
    }

    private func receive(_ document: NowPlayingDocument) {
        // The stream's own metadata (gaulatti/atlantide#45-1) is not read yet, so every field falls back to the document.
        details = NowPlayingMerge.merge(stream: .empty, document: document)
    }
}
