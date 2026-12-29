#if os(macOS)
import AppKit
import SwiftUI

/// Settings ▸ Sync: which databases this Mac keeps the same as on other devices, and those devices.
struct MacSyncSettingsTab: View {
    let sync: DeviceSyncService
    let listViewModel: DatabaseListViewModel
    let sessionStore: DatabaseSessionStore?
    var remove: (DeviceSyncStore.Peer) -> Void = { _ in }
    @State private var name = ""
    @State private var address = ""
    /// Why a database could not be switched, under that database.
    @State private var refusal: (databaseID: UUID, text: String)?
    @FocusState private var isNameFocused: Bool

    var body: some View {
        MacSettingsForm {
            MacSettingsRow("This Mac:") {
                TextField("Name", text: $name)
                    .labelsHidden()
                    .frame(width: 260)
                    .focused($isNameFocused)
                    .onSubmit(saveName)
                    .onChange(of: isNameFocused) { if isNameFocused == false { saveName() } }
                    .accessibilityIdentifier("settings.sync.name")
                settingsCaption("The name other devices show. Databases go directly from one of your devices to the other, encrypted, with no server in between.")
                if let problem = sync.problem { warning(problem) }
            }
            MacSettingsSeparator()
            MacSettingsRow("Databases:") { databaseRows }
            MacSettingsSeparator()
            MacSettingsRow("Paired devices:") {
                pairedRows
                if let notice = sync.notice {
                    Text(verbatim: notice).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("settings.sync.notice")
                }
            }
            MacSettingsSeparator()
            MacSettingsRow("Add a device:") {
                if let pairing = sync.pairing { pairingCard(pairing) } else { addRows }
            }
        }
        .onAppear { name = sync.deviceName }
        .onDisappear(perform: saveName)
    }

    private func saveName() {
        if name != sync.deviceName, name.isEmpty == false { sync.deviceName = name }
        name = sync.deviceName
    }

    private func warning(_ text: String) -> some View {
        Text(verbatim: text).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
    }

    private func card(@ViewBuilder _ content: () -> some View) -> some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 8) { content() }
                .padding(6)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: Databases

    private var databases: [DatabaseReference] { listViewModel.databases.filter { $0.isCloudBacked == false && $0.isReadOnly == false } }

    @ViewBuilder private var databaseRows: some View {
        if databases.isEmpty {
            Text("There is no database in a file on this Mac.").foregroundStyle(.secondary)
        }
        ForEach(databases) { database in
            HStack(alignment: .firstTextBaseline) {
                Text(verbatim: database.titleName).lineLimit(1).truncationMode(.middle)
                    .frame(width: 200, alignment: .leading)
                Picker("Sync", selection: mode(of: database.id)) {
                    Text("Off").tag(DeviceSyncStore.Mode.off)
                    Text("Internal").tag(DeviceSyncStore.Mode.internal)
                    Text("External").tag(DeviceSyncStore.Mode.external)
                }
                .macSettingsPopUp()
                .accessibilityLabel(Text("Sync \(database.titleName)"))
                .accessibilityIdentifier("settings.sync.mode.\(database.id.uuidString)")
            }
            if let refusal, refusal.databaseID == database.id { warning(refusal.text) }
        }
        settingsCaption("Internal: KeeWarden syncs with the devices paired below, when you press Sync. External: Syncthing or another program moves the file, and KeeWarden leaves it alone.")
    }

    private func mode(of id: UUID) -> Binding<DeviceSyncStore.Mode> {
        Binding {
            sync.mode(of: id)
        } set: { mode in
            do {
                let vaultID = sessionStore?.session(for: id)?.sharedRootID?.uuidString.lowercased()
                try sync.setMode(mode, of: id, vaultID: vaultID)
                refusal = nil
            } catch {
                refusal = (id, error.localizedDescription)
            }
        }
    }

    // MARK: Paired devices

    @ViewBuilder private var pairedRows: some View {
        if sync.peers.isEmpty {
            Text("None yet.").foregroundStyle(.secondary)
        }
        ForEach(sync.peers) { peer in
            let answer = sync.answers[peer.id]
            card {
                HStack(alignment: .firstTextBaseline) {
                    Text(verbatim: peer.name).fontWeight(.semibold)
                    if answer?.isAsking == true { ProgressView().controlSize(.mini) }
                    Spacer()
                    Button("Check Again") { sync.refresh(peer.id) }
                        .disabled(answer?.isAsking == true || sync.running != nil)
                    Button("Remove…") { remove(peer) }
                        .disabled(sync.running?.peerID == peer.id)
                }
                .controlSize(.small)
                if let error = answer?.error {
                    Text(verbatim: error).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                let own = sync.vaults.filter { vault in
                    vault.mode == .internal && databases.contains { $0.id == vault.databaseID }
                }
                if own.isEmpty {
                    Text("Set a database to Internal above to sync it with this device.")
                        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                ForEach(own, id: \.databaseID) { vault in vaultRow(vault, on: peer, answer: answer) }
            }
        }
    }

    @ViewBuilder
    private func vaultRow(_ vault: DeviceSyncStore.Vault, on peer: DeviceSyncStore.Peer, answer: DeviceSyncService.Answer?) -> some View {
        let id = vault.vaultID ?? ""
        let job = DeviceSyncService.Job(peerID: peer.id, vaultID: id)
        let remote = answer?.vaults.first { $0.id == id }
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: databases.first { $0.id == vault.databaseID }?.titleName ?? "")
                status(of: job, remote: remote, answer: answer)
                    .font(.caption)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            if sync.running == job {
                ProgressView().controlSize(.small)
            } else {
                Button("Sync") { sync.sync(id, with: peer.id) }
                    .disabled(remote == nil || sync.running != nil)
                    .accessibilityIdentifier("settings.sync.sync-button")
            }
        }
    }

    private func status(of job: DeviceSyncService.Job, remote: DeviceSyncMessage.Vault?, answer: DeviceSyncService.Answer?) -> Text {
        if sync.running == job { return Text("Syncing…").foregroundStyle(.secondary) }
        let state = remote.flatMap { sync.state(of: $0, on: job.peerID) }
        // What came of the last sync, until something changes again.
        let isOutdated = state != nil && state != .upToDate
        switch sync.outcomes[job] {
        case .failed(let text): return Text(verbatim: text).foregroundStyle(.red)
        case .canceled: return Text("Canceled; nothing was changed.").foregroundStyle(.secondary)
        case _ where isOutdated: break
        case .alreadyEqual: return Text("Already the same on both devices.").foregroundStyle(.green)
        case .received: return Text("Updated on this Mac.").foregroundStyle(.green)
        case .sent: return Text("Updated on the other device.").foregroundStyle(.green)
        case .merged: return Text("Merged; both devices have everything now.").foregroundStyle(.green)
        case nil: break
        }
        guard remote != nil else {
            guard let answer, answer.isAsking == false, answer.error == nil else { return Text("Not checked yet.").foregroundStyle(.secondary) }
            return Text("Sync is not on for this database on the other device.").foregroundStyle(.secondary)
        }
        return switch state {
        case .upToDate: Text("The same on both devices.").foregroundStyle(.secondary)
        case .newerThere: Text("Newer on the other device.").foregroundStyle(.orange)
        case .newerHere: Text("Newer on this Mac.").foregroundStyle(.orange)
        case .changedOnBoth: Text("Different on both devices; Sync merges them.").foregroundStyle(.orange)
        case nil: Text("Not checked yet.").foregroundStyle(.secondary)
        }
    }

    // MARK: Pairing

    @ViewBuilder private var addRows: some View {
        let strangers = sync.nearby.filter { device in sync.peers.contains { $0.id.hasPrefix(device.idStart) } == false }
        if strangers.isEmpty {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Looking for devices in this network…").foregroundStyle(.secondary)
            }
        }
        ForEach(strangers) { device in
            HStack(alignment: .firstTextBaseline) {
                Label { Text(verbatim: device.name) } icon: { Image(systemName: "desktopcomputer") }
                    .frame(width: 260, alignment: .leading)
                Button("Pair") { sync.pair(with: device) }
            }
        }
        settingsCaption("Open the Sync page on the other device too; it accepts pairing only while that page is open.")
        HStack(alignment: .firstTextBaseline) {
            TextField("Address", text: $address, prompt: Text("Name or IP address"))
                .labelsHidden()
                .frame(width: 260)
                .onSubmit(pairByAddress)
                .accessibilityIdentifier("settings.sync.address")
            Button("Pair", action: pairByAddress).disabled(address.trimmingCharacters(in: .whitespaces).isEmpty)
        }
        settingsCaption("By address, for a device in another network, for example over Tailscale.")
    }

    private func pairByAddress() { sync.pair(address: address) }

    @ViewBuilder private func pairingCard(_ pairing: DeviceSyncService.Pairing) -> some View {
        card {
            switch pairing {
            case .connecting(let name):
                HStack {
                    ProgressView().controlSize(.small)
                    Text("Connecting to “\(name)”…")
                    Spacer()
                    Button("Cancel") { sync.answerPairing(false) }
                }
            case .comparing(let code, let name):
                Text("Does “\(name)” show the same code?")
                Text(verbatim: code)
                    .font(.system(size: 34, weight: .semibold, design: .rounded).monospacedDigit())
                    .textSelection(.enabled)
                    .accessibilityIdentifier("settings.sync.code")
                HStack {
                    Button("Same Code") { sync.answerPairing(true) }.buttonStyle(.borderedProminent)
                    Button("Cancel") { sync.answerPairing(false) }
                }
                settingsCaption("If the codes differ, cancel: someone else is answering.")
            case .waiting(let name):
                HStack {
                    ProgressView().controlSize(.small)
                    Text("Confirm the code on “\(name)” too.")
                    Spacer()
                    Button("Cancel") { sync.answerPairing(false) }
                }
            }
        }
    }
}
#endif
