import Combine
import SwiftUI

/// Managing this television with the remote (gaulatti/atlantide#26). Native focusable controls only: the focus engine
/// moves between them, Select acts and Menu goes back.
struct DeviceControlView: View {
    @StateObject private var controls: DeviceControlModel
    @StateObject private var pairing: DevicePairingModel
    private let deviceCode: String
    private let onPaired: () -> Void

    init(deviceCode: String, credentials: any DeviceCredentialStoring, onPaired: @escaping () -> Void) {
        self.deviceCode = deviceCode
        self.onPaired = onPaired
        _controls = StateObject(wrappedValue: DeviceControlModel(deviceCode: deviceCode, store: credentials))
        _pairing = StateObject(wrappedValue: DevicePairingModel(deviceCode: deviceCode, store: credentials))
    }

    var body: some View {
        NavigationStack {
            List {
                if let notice = controls.notice {
                    Text(notice).foregroundStyle(.orange)
                }
                if controls.isPaired {
                    if let state = controls.state {
                        layoutSection(state)
                        positionsSection(state)
                        groupsSection(state)
                    } else {
                        ProgressView()
                    }
                } else {
                    pairingSection
                }
            }
            .navigationTitle("Device controls")
            .disabled(controls.busy)
        }
        .background(.black)
        .task {
            pairing.onPaired = {
                onPaired()
                Task { await controls.refresh() }
            }
            await controls.refresh()
        }
        .onDisappear { pairing.cancel() }
    }

    @ViewBuilder
    private var pairingSection: some View {
        Section("Pair this TV") {
            switch pairing.phase {
            case .idle:
                Text("Allow this TV to change its own layout and channels. The owner approves it in Celesti on the web.")
                Button("Get a pairing code") { Task { await pairing.begin() } }
            case .showing(let code):
                Text("In Celesti on the web, open Devices, choose this screen, “Pair TV access”, and enter:")
                Text(code).font(.system(size: 76, weight: .bold, design: .monospaced))
                if let notice = pairing.notice { Text(notice).foregroundStyle(.secondary) }
                Button("I entered the code") { Task { await pairing.claim() } }
                    .disabled(pairing.claimsLeft == 0)
                Button("Get a new code") { Task { await pairing.begin() } }
            case .paired:
                Text("This TV is paired.")
            case .failed(let message):
                Text(message)
                Button("Get a new code") { Task { await pairing.begin() } }
            }
        }
    }

    private func layoutSection(_ state: DeviceState) -> some View {
        Section("Layout") {
            ForEach(LayoutChoice.allCases, id: \.self) { choice in
                Button {
                    Task { await controls.perform(.setLayout(choice, from: state.layout)) }
                } label: {
                    HStack {
                        Text(title(choice))
                        Spacer()
                        if state.layout == choice { Image(systemName: "checkmark") }
                    }
                }
                .disabled(state.layout == choice)
            }
        }
    }

    @ViewBuilder
    private func positionsSection(_ state: DeviceState) -> some View {
        switch state.layout {
        case .single:
            Section("This screen") {
                channelLink("Play a channel") { .play(channelID: $0) }
                Button("Stop") { Task { await controls.perform(.stop) } }
            }
        case .quad:
            Section("Quad") {
                ForEach(Array(state.layout.positions), id: \.self) { position in
                    let name = Quadrant(rawValue: position)?.displayName ?? "Quadrant \(position + 1)"
                    NavigationLink("\(name): \(state.slot(position)?.channelName ?? "empty")") {
                        slotActions(
                            title: name,
                            filled: state.slot(position) != nil,
                            choose: { .quadPlay(channelID: $0, quadrant: position) },
                            audio: .quadAudio(position),
                            stop: .quadStop(position),
                            unblock: nil
                        )
                    }
                }
            }
        case .emergency:
            Section("Emergency pool") {
                channelLink("Add a channel to the pool") { .emergencyAdd(channelID: $0) }
                ForEach(Array(state.layout.positions), id: \.self) { position in
                    if let slot = state.slot(position) {
                        NavigationLink("Slot \(position + 1): \(slot.channelName ?? "channel")\(slot.blocked == true ? " (blocked)" : "")") {
                            slotActions(
                                title: "Slot \(position + 1)",
                                filled: true,
                                choose: nil,
                                audio: .emergencyAudio(position),
                                stop: .emergencyStop(position),
                                unblock: slot.blocked == true ? .emergencyUnblock(position) : nil
                            )
                        }
                    }
                }
            }
        }
    }

    private func slotActions(
        title: String,
        filled: Bool,
        choose: ((String) -> DeviceControlAction)?,
        audio: DeviceControlAction,
        stop: DeviceControlAction,
        unblock: DeviceControlAction?
    ) -> some View {
        List {
            if let notice = controls.notice { Text(notice).foregroundStyle(.orange) }
            if let choose { channelLink("Choose the channel", action: choose) }
            if filled {
                Button("Play its audio") { Task { await controls.perform(audio) } }
                Button("Stop") { Task { await controls.perform(stop) } }
            }
            if let unblock { Button("Unblock") { Task { await controls.perform(unblock) } } }
        }
        .navigationTitle(title)
        .disabled(controls.busy)
    }

    private func groupsSection(_ state: DeviceState) -> some View {
        Section("Channel groups") {
            NavigationLink("Add a channel to a group") {
                ChannelPickerView(deviceCode: deviceCode) { channel in
                    GroupPickerView(deviceCode: deviceCode, controls: controls, channel: channel)
                }
            }
        }
    }

    private func channelLink(_ label: String, action: @escaping (String) -> DeviceControlAction) -> some View {
        NavigationLink(label) {
            ChannelPickerView(deviceCode: deviceCode) { channel in
                ConfirmChannelView(controls: controls, channel: channel, action: action(channel.id))
            }
        }
    }

    private func title(_ choice: LayoutChoice) -> String {
        switch choice {
        case .single: "Single"
        case .quad: "Quad"
        case .emergency: "Emergency mode"
        }
    }
}

/// Groups, then the channels of one, from the same device routes the home screen reads.
private struct ChannelPickerView<Next: View>: View {
    let deviceCode: String
    @ViewBuilder let next: (CelestiChannel) -> Next
    @State private var groups: [CelestiChannelGroupSummary] = []
    @State private var error: String?

    var body: some View {
        List {
            if let error { Text(error) }
            ForEach(groups.filter { $0.channelCount > 0 }) { group in
                NavigationLink("\(group.name) (\(group.channelCount))") {
                    ChannelListView(deviceCode: deviceCode, group: group, next: next)
                }
            }
        }
        .navigationTitle("Choose a group")
        .task {
            do { groups = try await ChannelLibraryService().groupSummaries(deviceID: deviceCode) }
            catch { self.error = "The channel library cannot be loaded." }
        }
    }
}

private struct ChannelListView<Next: View>: View {
    let deviceCode: String
    let group: CelestiChannelGroupSummary
    @ViewBuilder let next: (CelestiChannel) -> Next
    @State private var loaded: CelestiChannelGroup?
    @State private var page = 0
    @State private var error: String?

    var body: some View {
        List {
            if let error { Text(error) }
            ForEach(loaded?.channels ?? []) { channel in
                NavigationLink(channel.tvgName) { next(channel) }
            }
            if let loaded, loaded.channels.count < loaded.total {
                Button("More channels") { Task { await loadNext() } }
            }
        }
        .navigationTitle(group.name)
        .task { if loaded == nil { await loadNext() } }
    }

    private func loadNext() async {
        do {
            let result = try await ChannelLibraryService().channels(deviceID: deviceCode, group: group, page: page + 1)
            loaded = loaded.map { $0.appendingPage(result) } ?? result
            page += 1
        } catch {
            self.error = "The channels cannot be loaded."
        }
    }
}

private struct ConfirmChannelView: View {
    @ObservedObject var controls: DeviceControlModel
    let channel: CelestiChannel
    let action: DeviceControlAction
    @State private var done = false

    var body: some View {
        List {
            if let notice = controls.notice { Text(notice).foregroundStyle(.orange) }
            if done { Text("Done. Press Menu to go back.") }
            Button("Use \(channel.tvgName)") { Task { done = await controls.perform(action) } }
                .disabled(controls.busy || done)
        }
        .navigationTitle(channel.tvgName)
    }
}

/// Only the owner's own groups can be added to; the source and ranking groups are made by Celesti.
private struct GroupPickerView: View {
    let deviceCode: String
    @ObservedObject var controls: DeviceControlModel
    let channel: CelestiChannel
    @State private var groups: [CelestiChannelGroupSummary] = []
    @State private var added: String?

    var body: some View {
        List {
            if let notice = controls.notice { Text(notice).foregroundStyle(.orange) }
            if let added { Text("Added to \(added).") }
            if groups.isEmpty { Text("There are no groups of your own yet. Create one in Celesti on the web.") }
            ForEach(groups) { group in
                Button(group.name) {
                    Task {
                        if await controls.perform(.addToGroup(groupID: group.id, channelID: channel.id)) { added = group.name }
                    }
                }
                .disabled(controls.busy)
            }
        }
        .navigationTitle("Add \(channel.tvgName) to…")
        .task {
            let all = (try? await ChannelLibraryService().groupSummaries(deviceID: deviceCode)) ?? []
            groups = all.filter { $0.kind == .collection }
        }
    }
}
