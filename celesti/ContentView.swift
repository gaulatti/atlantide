import AVKit
import Combine
import Sabella
import SwiftUI

struct ContentView: View {
    @EnvironmentObject private var appModel: CelestiAppModel
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        ZStack {
            if appModel.layoutMode == .emergency {
                EmergencyPlaybackView()
                    .environmentObject(appModel)
            } else if appModel.layoutMode == .quad {
                QuadPlaybackView()
                    .environmentObject(appModel)
            } else if let group = appModel.activeChannelGroup {
                LiveChannelGroupView(group: group)
            } else if let playback = appModel.playback {
                PlaybackRootView(playback: playback)
            } else {
                registrationRoot
            }

            if let callsign = appModel.callsign {
                SabellaTVCallsignOverlay(nickname: callsign.nickname, deviceCode: callsign.deviceCode)
            }
        }
        .task {
            appModel.startIfNeeded()
        }
        .fullScreenCover(isPresented: $appModel.deviceControlsPresented) {
            DeviceControlView(
                deviceCode: appModel.deviceId,
                credentials: appModel.credentials,
                onPaired: appModel.reconnectCommandStream
            )
        }
        .onChange(of: scenePhase, initial: true) { _, phase in
            appModel.handleScenePhase(phase)
        }
        .onExitCommand {
            // Channel playback owns Menu so the first press reveals the guide
            // and the second returns to the authenticated group browser.
            if appModel.activeChannelGroup == nil {
                appModel.handleExitCommand()
            }
        }
    }

    @ViewBuilder
    private var registrationRoot: some View {
        switch appModel.registrationState {
        case .pending:
            SabellaTVChromeScreen(productName: "Celesti") {
                VStack(spacing: 0) {
                    SabellaTVRegistration(deviceID: appModel.deviceId, demo: appModel.showDemoMode) {
                        let registrationURL = CelestiAPIConfiguration.endpoint("register/\(appModel.deviceId)")
                        if let image = QRCodeFactory.image(for: registrationURL.absoluteString, size: 360) {
                            Image(uiImage: image).interpolation(.none).resizable().scaledToFit()
                        } else {
                            ProgressView().tint(.black)
                        }
                    }
                    PairingCodeLine(enrollment: appModel.enrollment)
                }
            }
        case .standby:
            signedInHome
        case .demo:
            SabellaTVChromeScreen(productName: "Celesti") {
                SabellaTVLoadingState("Launching demo mode…")
            }
        }
    }

    private var signedInHome: some View {
        SabellaTVChannelHome(
            productName: "Celesti",
            state: channelHomeState,
            page: $appModel.channelBrowserPage,
            focusedGroupID: $appModel.focusedChannelGroupID,
            userName: appModel.nickname,
            userDetail: "Registered television · \(appModel.deviceId)",
            userActions: [
                SabellaTVUserAction(
                    id: "device-controls",
                    title: "Device controls",
                    subtitle: "Layout, quad and emergency channels, and channel groups.",
                    systemImage: "slider.horizontal.3"
                ),
                SabellaTVUserAction(
                    id: "refresh-channels",
                    title: "Refresh channel library",
                    subtitle: "Reload groups and channel availability from Celesti.",
                    systemImage: "arrow.clockwise"
                ),
            ],
            retry: { Task { await appModel.refreshChannelGroups() } },
            selectUserAction: { action in
                switch action.id {
                case "device-controls": appModel.deviceControlsPresented = true
                case "refresh-channels": Task { await appModel.refreshChannelGroups() }
                default: break
                }
            }
        ) { selected in
            guard let group = appModel.channelGroups.first(where: { $0.id == selected.id }) else { return }
            Task { await appModel.selectChannelGroup(group) }
        }
    }

    private var channelHomeState: SabellaTVChannelHomeState {
        if appModel.channelGroupsLoading { return .loading }
        if let error = appModel.channelGroupsError { return .failed(message: error) }
        if appModel.channelGroups.isEmpty { return .empty }
        return .ready(appModel.channelGroups.map {
            SabellaTVChannelGroupSummary(
                id: $0.id,
                name: $0.name,
                channelCount: $0.channelCount,
                systemImage: $0.kind.systemImage
            )
        })
    }
}

/// The pairing code beside the device code (gaulatti/atlantide#41).
private struct PairingCodeLine: View {
    @ObservedObject var enrollment: EnrollmentPairing

    var body: some View {
        if let code = enrollment.displayCode {
            HStack(spacing: 24) {
                SabellaTVSectionLabel("Pairing code")
                Text(code).font(BleeckerTypography.primary(52, weight: .semibold))
                Text("Enter it with the device code to let this TV manage itself")
                    .font(BleeckerTypography.secondary(28))
                    .foregroundStyle(BleeckerPalette.dark.textSecondary)
            }
            .padding(.bottom, 28)
        }
    }
}

private struct LiveChannelGroupView: View {
    @EnvironmentObject private var appModel: CelestiAppModel
    let group: CelestiChannelGroup

    var body: some View {
        SabellaTVLivePlayer(
            channels: channels,
            selection: Binding(
                get: { appModel.selectedChannelID ?? group.channels[0].id },
                set: { appModel.selectedChannelID = $0 }
            ),
            guideVisible: $appModel.channelGuideVisible,
            guideTitle: group.name,
            hasMoreChannels: group.channels.count < group.total,
            loadingMoreChannels: appModel.channelGuideLoadingMore,
            loadMoreChannels: appModel.loadMoreChannelsIfNeeded,
            onSelectionChanged: { selected in
                guard let channel = group.channels.first(where: { $0.id == selected.id }) else { return }
                appModel.selectLiveChannel(channel)
            },
            onPlaybackActivityChanged: appModel.handleLiveChannelPlaybackActivity,
            onExit: appModel.leaveChannelGroupPlayback
        )
    }

    private var channels: [SabellaTVChannel] {
        group.channels.enumerated().map { index, channel in
            let medium: SabellaTVChannelMedium
            switch channel.medium {
            case .television: medium = .television
            case .radio: medium = .radio
            case .automatic: medium = .automatic
            }
            return SabellaTVChannel(
                id: channel.id,
                streamURL: URL(string: channel.streamUrl)!,
                number: String(format: "%03d", index + 1),
                name: channel.tvgName,
                mark: String(channel.tvgName.prefix(3)).uppercased(),
                tone: [.sea, .red, .gold, .terracotta][index % 4],
                now: channel.tvgName,
                progress: 1,
                backgroundPlayback: channel.medium == .radio ? .audio : channel.medium == .television ? .suspend : .automatic,
                medium: medium,
                logoURL: channel.tvgLogo.flatMap { $0.isEmpty ? nil : URL(string: $0) }
            )
        }
    }
}

private struct PlaybackRootView: View {
    @EnvironmentObject private var appModel: CelestiAppModel

    let playback: PlaybackPresentation
    private static let qualityLabels = ["AUTO", "HD", "SD", "MED", "LOW", "MIN"]

    var body: some View {
        SabellaTVSinglePlayback(
            productName: "Celesti",
            station: playback.failedStreamName ?? playback.radioName ?? "Live stream",
            title: playback.streamTitle,
            isAudioOnly: playback.isAudioOnly,
            isBuffering: playback.isBuffering,
            isPlaying: !playback.isPaused,
            isFailed: playback.isPlaybackFailed,
            isDemo: playback.source == .demo,
            dvrVisible: appModel.dvrVisible,
            currentTime: playback.currentTime,
            duration: playback.duration,
            quality: qualityLabel,
            dvrAction: sabellaDVRAction,
            retry: appModel.retryPlayback,
            select: appModel.handlePlaybackSelect,
            restart: appModel.restartPlayback,
            togglePlayback: appModel.togglePlayPause,
            skipBackward: appModel.seekBackward,
            skipForward: appModel.seekForward,
            showTransport: { appModel.showDvrOverlay(action: .none) },
            exit: appModel.dismissPlayback
        ) {
            ZStack {
                if let coordinator = appModel.playerController.ksCoordinator,
                   let currentURL = appModel.playerController.currentURL {
                    KSVideoPlayer(coordinator: coordinator, url: currentURL, options: KSOptions())
                        .opacity(appModel.playerController.isUsingKSPlayer ? 1 : 0)
                }

                if !appModel.playerController.isUsingKSPlayer {
                    SabellaTVPlayerSurface(player: appModel.playerController.player, gravity: .resizeAspectFill)
                }

                if playback.isReconnecting { ReconnectingBadge() }
            }
        }
    }

    private var qualityLabel: String? {
        guard Self.qualityLabels.indices.contains(playback.qualityTier) else { return nil }
        return Self.qualityLabels[playback.qualityTier]
    }

    private var sabellaDVRAction: SabellaTVDVRAction {
        switch appModel.dvrAction {
        case .none: .none
        case .play: .play
        case .pause: .pause
        case .rewind: .rewind
        case .fastForward: .fastForward
        }
    }
}


#Preview {
    ContentView()
        .environmentObject(CelestiAppModel())
}
