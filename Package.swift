// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "AtlantideResilience",
    platforms: [
        .macOS(.v14),
        .tvOS(.v26),
    ],
    products: [
        .library(name: "AtlantideResilience", targets: ["AtlantideResilience"]),
    ],
    targets: [
        .target(
            name: "AtlantideResilience",
            path: "celesti",
            exclude: [
                "Assets.xcassets",
                "ContentView.swift",
                "DeviceControlView.swift",
                "DvrViews.swift",
                "EmergencyPlaybackView.swift",
                "EmergencyPlayerController.swift",
                "QuadPlaybackView.swift",
                "QuadPlayerController.swift",
                "Quadrant.swift",
                "TelemetryReporter.swift",
                "celestiApp.swift",
            ],
            sources: [
                "CelestiStore.swift",
                "CelestiAPIConfiguration.swift",
                "ChannelLibrary.swift",
                "ChannelViewingHistory.swift",
                "ChannelViewingRuntime.swift",
                "DeviceControl.swift",
                "DeviceCredential.swift",
                "MetadataCollector.swift",
                "PlaybackPresentation.swift",
                "PlaybackResiliencePolicy.swift",
                "StopCommandPolicy.swift",
                "StreamStallWatchdog.swift",
            ]
        ),
        .testTarget(
            name: "AtlantideResilienceTests",
            dependencies: ["AtlantideResilience"],
            path: "Tests/AtlantideResilienceTests"
        ),
    ]
)
