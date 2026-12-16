import AVFoundation
import Foundation

/// Receives an item's timed metadata and reports its title on the main actor.
///
/// AVPlayerItemMetadataOutput holds its delegate weakly: whoever sets a collector as the delegate must keep it alive
/// for as long as the item (PlayerController keeps it in `metadataCollector`).
nonisolated final class MetadataCollector: NSObject, AVPlayerItemMetadataOutputPushDelegate, Sendable {
    private let onTitle: @MainActor @Sendable (String?) -> Void

    init(onTitle: @escaping @MainActor @Sendable (String?) -> Void) {
        self.onTitle = onTitle
    }

    func metadataOutput(_ output: AVPlayerItemMetadataOutput, didOutputTimedMetadataGroups groups: sending [AVTimedMetadataGroup], from playerItemTrack: AVPlayerItemTrack?) {
        let items = groups
            .flatMap(\.items)
            .filter { item in
                item.commonKey?.rawValue == "title" ||
                item.identifier?.rawValue.localizedCaseInsensitiveContains("title") == true
            }

        guard let firstItem = items.first else { return }

        let onTitle = self.onTitle
        Task { @MainActor in
            let title = try? await firstItem.load(.stringValue)
            onTitle(title)
        }
    }
}
