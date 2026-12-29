#if os(macOS)
import Foundation
import Network
import Observation
import Security

/// Pairs with other devices and keeps database files the same, as the sync protocol, version 1, says.
/// It listens and looks for devices only while a database is synced this way or the Sync page is open.
@MainActor @Observable
final class DeviceSyncService {
    typealias Mode = DeviceSyncStore.Mode
    typealias Peer = DeviceSyncStore.Peer

    enum Outcome: Equatable {
        case alreadyEqual, received, sent, merged, canceled
        case failed(String)
    }

    /// A device that is announced in this network.
    struct Nearby: Identifiable, Equatable {
        let idStart: String
        let name: String
        let endpoint: NWEndpoint
        var id: String { idStart }
    }

    struct Answer: Equatable {
        var vaults: [DeviceSyncMessage.Vault] = []
        var error: String?
        var isAsking = false
    }

    enum Pairing: Equatable {
        case connecting(name: String)
        case comparing(code: String, name: String)
        /// This person said yes; the other one has not yet.
        case waiting(name: String)
    }

    struct Job: Hashable {
        let peerID: String
        let vaultID: String
    }

    private(set) var peers: [Peer]
    private(set) var vaults: [DeviceSyncStore.Vault]
    private(set) var nearby: [Nearby] = []
    private(set) var answers: [String: Answer] = [:]
    private(set) var pairing: Pairing?
    private(set) var running: Job?
    private(set) var outcomes: [Job: Outcome] = [:]
    /// Why other devices cannot reach this one, or a setting could not be kept.
    private(set) var problem: String?
    private(set) var notice: String?
    /// 0 while it does not listen.
    private(set) var port: UInt16 = 0
    /// SHA-256 of the files here, for the state shown beside each device.
    private(set) var hashes: [String: String] = [:]

    @ObservationIgnored let store: DeviceSyncStore
    @ObservationIgnored private let databases: any DeviceSyncDatabases
    @ObservationIgnored private let preferredPort: UInt16
    @ObservationIgnored private var identity: DeviceSyncIdentity?
    @ObservationIgnored private var listener: NWListener?
    @ObservationIgnored private var browser: NWBrowser?
    @ObservationIgnored private var guests: [ObjectIdentifier: DeviceSyncChannel] = [:]
    /// Those that are not known as paired, or not yet; the oldest first.
    @ObservationIgnored private var strangers: [DeviceSyncChannel] = []
    @ObservationIgnored private var isPageOpen = false
    @ObservationIgnored private var pairingChannel: DeviceSyncChannel?
    @ObservationIgnored private var personsAnswer: AsyncStream<Bool>.Continuation?
    @ObservationIgnored private var failedPairings = 0
    @ObservationIgnored private var pairingBlockedUntil = Date.distantPast
    /// Tests have two of them in one process and no network permission to wait for.
    @ObservationIgnored var announces = true
    @ObservationIgnored var turnTime: Duration = .seconds(1)

    static let maximumGuests = 8
    static let maximumStrangers = 4
    static let strangersTime: Duration = .seconds(15)
    static let revealTime: Duration = .seconds(10)
    static let confirmTime: Duration = .seconds(150)
    static let maximumAttempts = 3
    static let maximumTurns = 5
    static let pairingPause: TimeInterval = 60

    init(store: DeviceSyncStore, databases: any DeviceSyncDatabases, port: UInt16 = DeviceSyncProtocol.port) {
        self.store = store
        self.databases = databases
        preferredPort = port
        peers = store.peers
        vaults = store.vaults
        store.onWriteFailure = { [weak self] in self?.problem = $0.localizedDescription }
        if store.isDamaged { problem = String(localized: "The sync settings can't be read. Sync is off, and the file is left as it is.") }
    }

    var fingerprint: String { identity?.fingerprint ?? "" }

    var deviceName: String {
        get { access(keyPath: \.deviceName); return store.deviceName }
        set {
            withMutation(keyPath: \.deviceName) { store.deviceName = newValue }
            listener?.service = announcement
        }
    }

    // MARK: Settings

    func mode(of databaseID: UUID) -> Mode { vaults.first { $0.databaseID == databaseID }?.mode ?? .off }

    /// `vaultID` is known while the database is open; a copy that was synced before remembers it.
    func setMode(_ mode: Mode, of databaseID: UUID, vaultID: String?) throws {
        var vault = store.vault(for: databaseID)
        vault.vaultID = vaultID ?? vault.vaultID
        if mode == .internal {
            guard let id = vault.vaultID else {
                throw DeviceSyncFailure(String(localized: "Unlock this database first."))
            }
            if let other = store.internalVault(id), other.databaseID != databaseID {
                if let name = databases.name(of: other.databaseID) {
                    throw DeviceSyncFailure(String(localized: "Another copy of this database is synced already: “\(name)”."))
                }
                store.saveVault(.init(databaseID: other.databaseID, mode: .off))
            }
        }
        vault.mode = mode
        store.saveVault(vault)
        vaults = store.vaults
        updateNetwork()
        if isPageOpen { refreshAll() }
    }

    func setPageOpen(_ isOpen: Bool) {
        guard isOpen != isPageOpen else { return }
        isPageOpen = isOpen
        if isOpen {
            notice = nil
            outcomes = [:]
        } else {
            answerPairing(false)
        }
        updateNetwork()
        if isOpen { refreshAll() }
    }

    func removePeer(_ id: String) {
        guard let peer = store.peer(id) else { return }
        store.removePeer(id)
        peers = store.peers
        answers[id] = nil
        outcomes = outcomes.filter { $0.key.peerID != id }
        for guest in guests.values where guest.fingerprint == id { guest.close() }
        notice = String(localized: "“\(peer.name)” can no longer sync with this Mac.")
    }

    // MARK: Network

    /// Also called when the app comes to the front: the network may have been away.
    func updateNetwork() {
        let isWanted = store.isDamaged == false && (isPageOpen || store.vaults.contains { $0.mode == .internal })
        guard isWanted else { return stopNetwork() }
        do {
            let identity = try ownIdentity()
            if listener == nil { try listen(as: identity, on: preferredPort) }
            if browser == nil, announces { browse(as: identity) }
        } catch {
            problem = error.localizedDescription
        }
    }

    private func ownIdentity() throws -> DeviceSyncIdentity {
        if let identity { return identity }
        let loaded = try DeviceSyncIdentity.load(from: store.directory)
        identity = loaded
        return loaded
    }

    private var announcement: NWListener.Service? {
        guard announces, let identity else { return nil }
        return .init(name: store.deviceName, type: DeviceSyncProtocol.serviceType, domain: "local",
                     txtRecord: NWTXTRecord(["v": "1", "id": String(identity.fingerprint.prefix(DeviceSyncProtocol.idStartLength))]))
    }

    private func listen(as identity: DeviceSyncIdentity, on wanted: UInt16) throws {
        let listener = try NWListener(using: DeviceSyncChannel.parameters(identity), on: NWEndpoint.Port(rawValue: wanted) ?? .any)
        listener.service = announcement
        listener.newConnectionHandler = { [weak self] connection in
            MainActor.assumeIsolated {
                guard let self else { return connection.cancel() }
                self.welcome(DeviceSyncChannel(connection))
            }
        }
        listener.stateUpdateHandler = { [weak self, weak listener] state in
            MainActor.assumeIsolated {
                guard let self, let listener, self.listener === listener else { return }
                switch state {
                case .ready:
                    self.port = listener.port?.rawValue ?? 0
                    self.problem = nil
                case .failed(let error), .waiting(let error):
                    listener.cancel()
                    self.listener = nil
                    self.port = 0
                    // The announcement carries the port, so any other one does as well.
                    if case .posix(.EADDRINUSE) = error, wanted != 0 {
                        try? self.listen(as: identity, on: 0)
                    } else {
                        self.problem = String(localized: "Other devices cannot reach this Mac: \(error.localizedDescription)")
                    }
                default: break
                }
            }
        }
        self.listener = listener
        listener.start(queue: .main)
    }

    private func browse(as identity: DeviceSyncIdentity) {
        let browser = NWBrowser(for: .bonjourWithTXTRecord(type: DeviceSyncProtocol.serviceType, domain: "local"), using: NWParameters())
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            MainActor.assumeIsolated { self?.found(results, own: identity.fingerprint) }
        }
        browser.stateUpdateHandler = { [weak self, weak browser] state in
            MainActor.assumeIsolated {
                guard let self, let browser, self.browser === browser, case .failed = state else { return }
                browser.cancel()
                self.browser = nil
                self.nearby = []
            }
        }
        self.browser = browser
        browser.start(queue: .main)
    }

    private func found(_ results: Set<NWBrowser.Result>, own: String) {
        let known = Set(nearby.map(\.idStart))
        var devices: [String: Nearby] = [:]
        for result in results {
            guard case .bonjour(let record) = result.metadata, let id = record["id"], id.count == DeviceSyncProtocol.idStartLength,
                  own.hasPrefix(id) == false, case .service(let name, _, _, _) = result.endpoint else { continue }
            devices[id] = Nearby(idStart: id, name: DeviceSyncProtocol.shownName(name), endpoint: result.endpoint)
        }
        nearby = devices.values.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        guard isPageOpen else { return }
        for peer in peers where nearby.contains(where: { peer.id.hasPrefix($0.idStart) && known.contains($0.idStart) == false }) {
            refresh(peer.id)
        }
    }

    private func stopNetwork() {
        listener?.cancel()
        listener = nil
        port = 0
        browser?.cancel()
        browser = nil
        nearby = []
        for guest in guests.values where guest !== pairingChannel { guest.close() }
    }

    private func hello() -> DeviceSyncMessage {
        var message = DeviceSyncMessage("hello")
        message.versions = [DeviceSyncProtocol.version]
        message.app = "KeeWarden"
        message.name = store.deviceName
        message.port = Int(port)
        return message
    }

    private static func speaksOurVersion(_ hello: DeviceSyncMessage) -> Bool {
        hello.type == "hello" && hello.versions?.contains(DeviceSyncProtocol.version) == true
    }

    // MARK: The side that answers

    private func welcome(_ channel: DeviceSyncChannel) {
        // A new one takes the place of the oldest, so none of them keeps the others out.
        let idle = strangers.filter { $0 !== pairingChannel }
        if idle.count >= Self.maximumStrangers { idle[0].cancel() }
        strangers.append(channel)
        channel.setDeadline(Self.strangersTime)
        guests[ObjectIdentifier(channel)] = channel
        Task {
            // Whatever a guest does wrong ends its connection and nothing else.
            try? await serve(channel)
            channel.close()
            guests[ObjectIdentifier(channel)] = nil
            strangers.removeAll { $0 === channel }
        }
    }

    private func serve(_ channel: DeviceSyncChannel) async throws {
        try await channel.open()
        channel.isTrusted = store.peer(channel.fingerprint) != nil
        if channel.isTrusted {
            strangers.removeAll { $0 === channel }
            guard guests.count - strangers.count <= Self.maximumGuests else { return }
            channel.setDeadline(nil)
        }
        let greeting = try await channel.receive().message
        guard Self.speaksOurVersion(greeting) else { return try await channel.send(.error("version")) }
        try await channel.send(hello())
        while true {
            let (message, file) = try await channel.receive()
            if message.type == "pair" {
                return try await answerPairing(message, greeting: greeting, on: channel)
            }
            // Asked again each time: the device may have been removed while it is connected.
            guard store.peer(channel.fingerprint) != nil else { return try await channel.send(.error("not-paired")) }
            do {
                switch message.type {
                case "list": try await channel.send(list())
                case "get": try await serveGet(message, on: channel)
                case "put": try await channel.send(servePut(message, file: file ?? Data(), from: channel))
                case "synced": try await channel.send(serveSynced(message, from: channel.fingerprint))
                case "error": break
                default: try await channel.send(.error("unsupported"))
                }
            } catch let failure as DeviceSyncFailure where failure.code != nil {
                try await channel.send(.error(failure.code ?? "failed"))
            } catch let failure as DeviceSyncFailure {
                throw failure
            } catch {
                try await channel.send(.error("failed", error.localizedDescription))
            }
        }
    }

    private func offered(_ vaultID: String?) throws -> DeviceSyncStore.Vault {
        guard let vault = store.internalVault(vaultID), databases.name(of: vault.databaseID) != nil else {
            throw DeviceSyncFailure(remote: "unknown-vault")
        }
        return vault
    }

    private func list() async -> DeviceSyncMessage {
        var answer = DeviceSyncMessage("vaults")
        var offers: [DeviceSyncMessage.Vault] = []
        for vault in store.vaults where vault.mode == .internal {
            guard let id = vault.vaultID, let name = databases.name(of: vault.databaseID),
                  let file = try? await databases.read(vault.databaseID) else { continue }
            let sha256 = await Self.sha256(file.data)
            noteOwn(id, sha256)
            offers.append(.init(id: id, name: name, sha256: sha256, size: file.data.count,
                                modified: file.modified?.ISO8601Format(), busy: databases.isBusy(vault.databaseID)))
        }
        answer.vaults = offers
        return answer
    }

    private static func sha256(_ data: Data) async -> String {
        await Task.detached(priority: .userInitiated) { DeviceSyncProtocol.sha256(data) }.value
    }

    private func refuseWhileSyncing(_ vaultID: String?) throws {
        if let running, running.vaultID == vaultID { throw DeviceSyncFailure(remote: "syncing") }
    }

    private func serveGet(_ message: DeviceSyncMessage, on channel: DeviceSyncChannel) async throws {
        let vault = try offered(message.id)
        try refuseWhileSyncing(message.id)
        let file = try await databases.read(vault.databaseID).data
        var answer = DeviceSyncMessage("file")
        answer.id = message.id
        answer.sha256 = await Self.sha256(file)
        try await channel.send(answer, file: file)
    }

    private func servePut(_ message: DeviceSyncMessage, file: Data, from channel: DeviceSyncChannel) async throws -> DeviceSyncMessage {
        let vault = try offered(message.id)
        let peerID = channel.fingerprint, vaultID = message.id ?? ""
        let sha256 = await Self.sha256(file)
        guard sha256 == message.sha256, file.starts(with: DeviceSyncProtocol.databaseSignature), let expected = message.expected else {
            throw DeviceSyncFailure(remote: "invalid")
        }
        try refuseWhileSyncing(message.id)
        if databases.isBusy(vault.databaseID) { throw DeviceSyncFailure(remote: "busy") }
        let current = try await databases.read(vault.databaseID).data
        let own = await Self.sha256(current)
        noteOwn(vaultID, own)
        if own == sha256 {
            store.setBase(peer: peerID, vault: vaultID, to: sha256)
            return done(message.id, sha256)
        }
        guard own == expected else { throw DeviceSyncFailure(remote: "changed") }
        if store.wasHere(vault: vaultID, sha256) { throw DeviceSyncFailure(remote: "outdated") }
        guard store.belongsToOther(than: vaultID, sha256) == false, DeviceSyncFileCost.isAcceptable(file, current: current) else {
            throw DeviceSyncFailure(remote: "invalid")
        }
        switch await databases.judge(vault.databaseID, file) {
        case .fits: break
        case .otherKey: throw DeviceSyncFailure(remote: "different-key")
        case .otherDatabase: throw DeviceSyncFailure(remote: "invalid")
        }
        // Opening it takes a while: the device may be gone or unpaired, and someone may have begun to type.
        guard channel.isOpen else { throw DeviceSyncFailure.closed }
        try refuseWhileSyncing(message.id)
        if databases.isBusy(vault.databaseID) { throw DeviceSyncFailure(remote: "busy") }
        guard store.peer(peerID) != nil else { throw DeviceSyncFailure(remote: "not-paired") }
        _ = try offered(message.id)
        try await databases.replace(vault.databaseID, with: file, expected: expected)
        store.setBase(peer: peerID, vault: vaultID, to: sha256)
        noteOwn(vaultID, sha256)
        Task { await databases.reload(vault.databaseID) }
        return done(message.id, sha256)
    }

    private func serveSynced(_ message: DeviceSyncMessage, from peerID: String) async throws -> DeviceSyncMessage {
        let vault = try offered(message.id)
        let sha256 = await Self.sha256(try databases.read(vault.databaseID).data)
        noteOwn(message.id ?? "", sha256)
        guard sha256 == message.sha256 else { throw DeviceSyncFailure(remote: "changed") }
        store.setBase(peer: peerID, vault: message.id ?? "", to: sha256)
        return done(message.id, sha256)
    }

    private func done(_ id: String?, _ sha256: String) -> DeviceSyncMessage {
        var answer = DeviceSyncMessage("done")
        answer.id = id
        answer.sha256 = sha256
        return answer
    }

    // MARK: Pairing

    func pair(with device: Nearby) { pair(at: device.endpoint, name: device.name, port: 0) }

    /// A name or an IP address, with an optional port: the way for Tailscale, which carries no announcements.
    func pair(address text: String) {
        guard let (host, port) = Self.hostAndPort(text) else {
            notice = String(localized: "Enter a name or an IP address.")
            return
        }
        pair(at: .hostPort(host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: port) ?? .any), name: host, port: port)
    }

    static func hostAndPort(_ text: String) -> (String, UInt16)? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        var host = text
        var port = DeviceSyncProtocol.port
        if text.hasPrefix("["), let end = text.firstIndex(of: "]") {
            host = String(text[text.index(after: text.startIndex)..<end])
            let rest = text[text.index(after: end)...]
            if rest.isEmpty == false {
                guard rest.hasPrefix(":"), let given = UInt16(rest.dropFirst()), given != 0 else { return nil }
                port = given
            }
        } else if text.filter({ $0 == ":" }).count == 1, let colon = text.firstIndex(of: ":") {
            guard let given = UInt16(text[text.index(after: colon)...]), given != 0 else { return nil }
            host = String(text[..<colon])
            port = given
        }
        guard host.isEmpty == false, host.contains(where: { $0.isWhitespace || $0 == "/" }) == false else { return nil }
        return (host, port)
    }

    private func pair(at endpoint: NWEndpoint, name: String, port: UInt16) {
        guard pairing == nil else { return }
        pairing = .connecting(name: name)
        notice = nil
        Task {
            do {
                let identity = try ownIdentity()
                let channel = DeviceSyncChannel(NWConnection(to: endpoint, using: try DeviceSyncChannel.parameters(identity)))
                pairingChannel = channel
                defer { channel.close() }
                try await channel.open()
                guard channel.fingerprint != identity.fingerprint else {
                    throw DeviceSyncFailure(String(localized: "This is the same device."))
                }
                try await channel.send(hello())
                let greeting = try await expect(channel.receive().message)
                guard Self.speaksOurVersion(greeting) else { throw DeviceSyncFailure.version }

                let nonce = try Self.randomNonce()
                var start = DeviceSyncMessage("pair")
                start.commit = DeviceSyncProtocol.commit(nonce: nonce)
                try await channel.send(start)
                let answer = try await expect(channel.receive().message)
                guard answer.type == "pair-nonce", let other = Self.nonce(in: answer) else { throw DeviceSyncFailure.unexpected }
                var reveal = DeviceSyncMessage("pair-reveal")
                reveal.nonce = DeviceSyncProtocol.hex(nonce)
                try await channel.send(reveal)
                let code = DeviceSyncProtocol.code(initiator: Self.raw(identity.fingerprint), responder: Self.raw(channel.fingerprint),
                                                   initiatorNonce: nonce, responderNonce: other)
                try await comparePeople(code, greeting: greeting, reachedPort: port, on: channel)
            } catch {
                endPairing(error)
            }
        }
    }

    private func answerPairing(_ message: DeviceSyncMessage, greeting: DeviceSyncMessage, on channel: DeviceSyncChannel) async throws {
        guard isPageOpen, pairing == nil, Date.now >= pairingBlockedUntil, let identity, let commit = message.commit else {
            return try await channel.send(.error("pairing"))
        }
        pairing = .connecting(name: DeviceSyncProtocol.shownName(greeting.name))
        pairingChannel = channel
        notice = nil
        // Only an attempt that showed a code was a chance to guess it; others must not block anyone.
        var hasShownCode = false
        do {
            channel.setDeadline(Self.revealTime)
            let nonce = try Self.randomNonce()
            var answer = DeviceSyncMessage("pair-nonce")
            answer.nonce = DeviceSyncProtocol.hex(nonce)
            try await channel.send(answer)
            let reveal = try await expect(channel.receive().message)
            guard reveal.type == "pair-reveal", let other = Self.nonce(in: reveal), DeviceSyncProtocol.commit(nonce: other) == commit else {
                try? await channel.send(.error("pairing"))
                throw DeviceSyncFailure.unexpected
            }
            let code = DeviceSyncProtocol.code(initiator: Self.raw(channel.fingerprint), responder: Self.raw(identity.fingerprint),
                                               initiatorNonce: other, responderNonce: nonce)
            hasShownCode = true
            channel.setDeadline(Self.confirmTime)
            try await comparePeople(code, greeting: greeting, reachedPort: 0, on: channel)
            failedPairings = 0
        } catch {
            if hasShownCode { failedPairings += 1 }
            if failedPairings >= Self.maximumAttempts {
                failedPairings = 0
                pairingBlockedUntil = .now.addingTimeInterval(Self.pairingPause)
            }
            endPairing(error)
        }
    }

    /// Saved only after this person and the other one both said that the codes are the same.
    private func comparePeople(_ code: String, greeting: DeviceSyncMessage, reachedPort: UInt16, on channel: DeviceSyncChannel) async throws {
        let name = DeviceSyncProtocol.shownName(greeting.name)
        let (answers, continuation) = AsyncStream.makeStream(of: Bool.self)
        personsAnswer = continuation
        defer {
            personsAnswer?.finish()
            personsAnswer = nil
        }
        // The page may have been left on the way here.
        guard isPageOpen else {
            try? await channel.send(.error("declined"))
            throw DeviceSyncFailure(String(localized: "Pairing canceled."))
        }
        pairing = .comparing(code: code, name: name)
        try await withThrowingTaskGroup(of: Bool.self) { group in
            group.addTask { try await self.otherAgrees(on: channel) }
            group.addTask { try await self.personAgrees(answers, name: name, on: channel) }
            group.addTask {
                try await Task.sleep(for: DeviceSyncChannel.silenceForPerson)
                return false
            }
            var agreed = 0
            do {
                while agreed < 2, let answer = try await group.next() {
                    guard answer else { throw DeviceSyncFailure.silent }
                    agreed += 1
                }
                group.cancelAll()
            } catch {
                // Ends the wait for the other side as well.
                group.cancelAll()
                channel.close()
                try? await Task.sleep(for: .milliseconds(300))
                channel.cancel()
                throw error
            }
        }
        let given = UInt16(clamping: greeting.port ?? 0)
        let peer = Peer(id: channel.fingerprint, name: name, address: channel.address, port: given != 0 ? given : reachedPort)
        store.savePeer(peer)
        peers = store.peers
        pairing = nil
        pairingChannel = nil
        notice = String(localized: "Paired with “\(name)”.")
        // The other side saves this Mac at the same moment.
        Task {
            try? await Task.sleep(for: .milliseconds(500))
            refresh(peer.id)
        }
    }

    private func otherAgrees(on channel: DeviceSyncChannel) async throws -> Bool {
        let answer = try await expect(channel.receive(within: DeviceSyncChannel.silenceForPerson).message)
        guard answer.type == "pair-confirm" else { throw DeviceSyncFailure.unexpected }
        return true
    }

    private func personAgrees(_ answers: AsyncStream<Bool>, name: String, on channel: DeviceSyncChannel) async throws -> Bool {
        for await isSame in answers {
            guard isSame else {
                try? await channel.send(.error("declined"))
                throw DeviceSyncFailure(String(localized: "Pairing canceled."))
            }
            try await channel.send(.init("pair-confirm"))
            pairing = .waiting(name: name)
            return true
        }
        throw DeviceSyncFailure.silent
    }

    /// The person compared the codes, or gives up at any step.
    func answerPairing(_ isSame: Bool) {
        guard pairing != nil else { return }
        if let personsAnswer {
            if case .waiting = pairing, isSame == false {
                pairingChannel?.cancel()
            } else {
                personsAnswer.yield(isSame)
            }
        } else if isSame == false {
            pairingChannel?.cancel()
        }
    }

    private func endPairing(_ error: Error) {
        pairing = nil
        pairingChannel = nil
        notice = error.localizedDescription
    }

    private func expect(_ message: DeviceSyncMessage) throws -> DeviceSyncMessage {
        if message.type == "error" { throw DeviceSyncFailure(remote: message.code) }
        return message
    }

    private static func raw(_ fingerprint: String) -> Data { DeviceSyncProtocol.data(hex: fingerprint) ?? Data() }

    private static func nonce(in message: DeviceSyncMessage) -> Data? {
        message.nonce.flatMap(DeviceSyncProtocol.data(hex:)).flatMap { $0.count == DeviceSyncProtocol.nonceSize ? $0 : nil }
    }

    private static func randomNonce() throws -> Data {
        var bytes = [UInt8](repeating: 0, count: DeviceSyncProtocol.nonceSize)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else { throw DeviceSyncIdentity.Unusable() }
        return Data(bytes)
    }

    // MARK: The side that asks

    private func connect(to peer: Peer) async throws -> DeviceSyncChannel {
        let parameters = try DeviceSyncChannel.parameters(ownIdentity())
        // Anyone in the network can announce anything, so that is tried first and never kept.
        var endpoints = nearby.filter { peer.id.hasPrefix($0.idStart) }.map(\.endpoint)
        let announced = endpoints.count
        if peer.address.isEmpty == false, let port = NWEndpoint.Port(rawValue: peer.port == 0 ? DeviceSyncProtocol.port : peer.port) {
            endpoints.append(.hostPort(host: NWEndpoint.Host(peer.address), port: port))
        }
        var failure: Error = DeviceSyncFailure.silent
        for (index, endpoint) in endpoints.enumerated() {
            let channel = DeviceSyncChannel(NWConnection(to: endpoint, using: parameters))
            do {
                try await channel.open()
                // Whoever has this address now: only the paired certificate counts.
                guard channel.fingerprint == peer.id else {
                    throw DeviceSyncFailure(String(localized: "Another device answered at this address."))
                }
                channel.isTrusted = true
                try await channel.send(hello())
                let greeting = try await expect(channel.receive().message)
                guard Self.speaksOurVersion(greeting) else { throw DeviceSyncFailure.version }
                if index >= announced { remember(peer, port: greeting.port) }
                return channel
            } catch {
                channel.close()
                failure = error
            }
        }
        throw failure
    }

    /// The port it listens on now, for the address that is known.
    private func remember(_ peer: Peer, port: Int?) {
        guard var known = store.peer(peer.id) else { return }
        if let port = port.flatMap(UInt16.init(exactly:)), port != 0 { known.port = port }
        guard known != store.peer(peer.id) else { return }
        store.savePeer(known)
        peers = store.peers
    }

    func refreshAll() {
        for peer in peers { refresh(peer.id) }
    }

    /// Asks a paired device for its databases.
    func refresh(_ peerID: String) {
        guard let peer = store.peer(peerID), answers[peerID]?.isAsking != true else { return }
        answers[peerID, default: Answer()].isAsking = true
        Task {
            do {
                let channel = try await connect(to: peer)
                defer { channel.close() }
                _ = try await askForList(channel, peerID: peerID)
            } catch {
                if store.peer(peerID) != nil { answers[peerID] = Answer(error: error.localizedDescription) }
            }
        }
    }

    private func ask(_ channel: DeviceSyncChannel, _ message: DeviceSyncMessage, file: Data? = nil) async throws -> (message: DeviceSyncMessage, file: Data?) {
        try await channel.send(message, file: file)
        let answer = try await channel.receive()
        return (try expect(answer.message), answer.file)
    }

    private func askForList(_ channel: DeviceSyncChannel, peerID: String) async throws -> [DeviceSyncMessage.Vault] {
        // Only what both have, and each once, however long the list is.
        var ids = Set<String>()
        let found = (try await ask(channel, .init("list")).message.vaults ?? []).filter {
            store.internalVault($0.id) != nil && ids.insert($0.id).inserted
        }
        // Equal now, so whichever changes next is the newer one.
        for remote in found {
            guard let vault = store.internalVault(remote.id), let file = try? await databases.read(vault.databaseID) else { continue }
            let own = await Self.sha256(file.data)
            noteOwn(remote.id, own)
            if own == remote.sha256 { store.setBase(peer: peerID, vault: remote.id, to: own) }
        }
        if store.peer(peerID) != nil { answers[peerID] = Answer(vaults: found) }
        return found
    }

    private func noteOwn(_ vaultID: String, _ sha256: String) {
        if hashes[vaultID] != sha256 { hashes[vaultID] = sha256 }
        store.remember(vault: vaultID, sha256)
    }

    /// A file that was here before is not newer. Merging shows what it would change, and loses nothing.
    private func compare(_ vaultID: String, here: String, there: String, peerID: String) -> DeviceSyncProtocol.State {
        let state = DeviceSyncProtocol.compare(here: here, there: there, base: store.base(peer: peerID, vault: vaultID))
        return state == .newerThere && store.wasHere(vault: vaultID, there) ? .changedOnBoth : state
    }

    /// How a database here and on that device relate, as far as it is known.
    func state(of vault: DeviceSyncMessage.Vault, on peerID: String) -> DeviceSyncProtocol.State? {
        hashes[vault.id].map { compare(vault.id, here: $0, there: vault.sha256, peerID: peerID) }
    }

    func sync(_ vaultID: String, with peerID: String) {
        let job = Job(peerID: peerID, vaultID: vaultID)
        guard running == nil, let peer = store.peer(peerID) else { return }
        running = job
        outcomes[job] = nil
        Task {
            do {
                outcomes[job] = try await run(vaultID, with: peer)
            } catch {
                outcomes[job] = .failed(error.localizedDescription)
            }
            running = nil
            refresh(peerID)
        }
    }

    private func run(_ vaultID: String, with peer: Peer) async throws -> Outcome {
        var outcome = Outcome.alreadyEqual
        var attempts = 0, merges = 0, turns = 0
        /// The other device had this file before, for example when it came from a backup.
        var isOutdated = false
        while true {
            let channel = try await connect(to: peer)
            defer { channel.close() }
            /// Set by a merge, which needs a new connection.
            var isMerged = false
            while isMerged == false {
                do {
                    let found = try await askForList(channel, peerID: peer.id)
                    guard let remote = found.first(where: { $0.id == vaultID }), let vault = store.internalVault(vaultID),
                          databases.name(of: vault.databaseID) != nil else { throw DeviceSyncFailure.notShared }
                    if databases.isBusy(vault.databaseID) { throw DeviceSyncFailure.busyHere }
                    let own = try await databases.read(vault.databaseID).data
                    let here = await Self.sha256(own)
                    noteOwn(vaultID, here)
                    var state = compare(vaultID, here: here, there: remote.sha256, peerID: peer.id)
                    if isOutdated, state == .newerHere { state = .changedOnBoth }
                    switch state {
                    case .upToDate:
                        store.setBase(peer: peer.id, vault: vaultID, to: here)
                        try await tellSynced(vaultID, here, on: channel)
                        return outcome
                    case .newerThere:
                        let (file, there) = try await get(vaultID, of: vault.databaseID, current: own, on: channel)
                        // Opening it takes a while: the device may be gone or unpaired, and someone may have begun to type.
                        guard channel.isOpen, store.peer(peer.id) != nil, store.internalVault(vaultID) == vault else { throw DeviceSyncFailure.closed }
                        if store.wasHere(vault: vaultID, there) { continue }
                        if databases.isBusy(vault.databaseID) { throw DeviceSyncFailure.busyHere }
                        try await databases.replace(vault.databaseID, with: file, expected: here)
                        store.setBase(peer: peer.id, vault: vaultID, to: there)
                        noteOwn(vaultID, there)
                        // Both files are the same already; without this message the other side only learns it later.
                        try? await tellSynced(vaultID, there, on: channel)
                        await databases.reload(vault.databaseID)
                        return outcome == .merged ? .merged : .received
                    case .newerHere:
                        var put = DeviceSyncMessage("put")
                        put.id = vaultID
                        put.expected = remote.sha256
                        put.sha256 = here
                        let answer = try await ask(channel, put, file: own).message
                        guard answer.type == "done", answer.sha256 == here else { throw DeviceSyncFailure.unexpected }
                        store.setBase(peer: peer.id, vault: vaultID, to: here)
                        return outcome == .merged ? .merged : .sent
                    case .changedOnBoth:
                        merges += 1
                        guard merges <= Self.maximumAttempts else { throw DeviceSyncFailure.keepsChanging }
                        let (file, there) = try await get(vaultID, of: vault.databaseID, current: own, on: channel)
                        // A person may look at the changes for as long as they like: the devices connect again after that.
                        channel.close()
                        guard try await databases.merge(vault.databaseID, file) else { return .canceled }
                        // The own file holds everything of theirs now, so theirs is the older one from here on.
                        store.setBase(peer: peer.id, vault: vaultID, to: there)
                        outcome = .merged
                        isOutdated = false
                        isMerged = true
                    }
                } catch let failure as DeviceSyncFailure where failure.code == "changed" {
                    attempts += 1
                    guard attempts < Self.maximumAttempts else { throw DeviceSyncFailure.keepsChanging }
                } catch let failure as DeviceSyncFailure where failure.code == "outdated" {
                    attempts += 1
                    guard attempts < Self.maximumAttempts else { throw failure }
                    isOutdated = true
                } catch let failure as DeviceSyncFailure where failure.code == "syncing" {
                    // Both started at once. The one with the lower fingerprint waits for its turn, the other one gives up.
                    turns += 1
                    guard fingerprint < peer.id, turns <= Self.maximumTurns else { throw failure }
                    try await Task.sleep(for: turnTime)
                }
            }
        }
    }

    private func get(_ vaultID: String, of databaseID: UUID, current: Data, on channel: DeviceSyncChannel) async throws -> (Data, String) {
        var get = DeviceSyncMessage("get")
        get.id = vaultID
        let (message, file) = try await ask(channel, get)
        guard message.type == "file", let file, let sha256 = message.sha256, await Self.sha256(file) == sha256,
              file.starts(with: DeviceSyncProtocol.databaseSignature) else { throw DeviceSyncFailure.unexpected }
        guard store.belongsToOther(than: vaultID, sha256) == false, DeviceSyncFileCost.isAcceptable(file, current: current) else {
            throw DeviceSyncFailure.notAcceptable
        }
        switch await databases.judge(databaseID, file) {
        case .fits: return (file, sha256)
        case .otherKey: throw DeviceSyncFailure.differentKey
        case .otherDatabase: throw DeviceSyncFailure.notAcceptable
        }
    }

    private func tellSynced(_ vaultID: String, _ sha256: String, on channel: DeviceSyncChannel) async throws {
        var synced = DeviceSyncMessage("synced")
        synced.id = vaultID
        synced.sha256 = sha256
        _ = try await ask(channel, synced)
    }
}
#endif
