import Foundation

enum PlaybackSource: Equatable {
    case remoteCommand
    case demo
}

struct PlaybackPresentation: Equatable {
    var source: PlaybackSource
    var radioName: String?
    var streamTitle: String?
    var isAudioOnly: Bool
    var isBuffering: Bool
    var isPaused: Bool = false
    var currentTime: Double = 0
    var duration: Double = 0
    var qualityTier: Int = 3
    var isPlaybackFailed: Bool = false
    var failedStreamName: String? = nil
    /// The stall watchdog is restarting the stream (the "Reconnecting…" badge).
    var isReconnecting: Bool = false
}
