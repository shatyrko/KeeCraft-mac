#if os(macOS)
import Foundation
import Network
import Security

/// One encrypted connection to another device: whole messages both ways, each with a file if it has one.
@MainActor
final class DeviceSyncChannel {
    static let connectTime: Duration = .seconds(10)
    static let silence: Duration = .seconds(30)
    static let silenceForPerson: Duration = .seconds(120)

    private let connection: NWConnection
    /// Of the certificate the other side proved to own; empty before the handshake.
    private(set) var fingerprint = ""
    /// Only a paired device may send files and long messages.
    var isTrusted = false
    private var isClosed = false
    private var lastProblem: NWError?
    private var opening: CheckedContinuation<Void, Error>?
    /// Read ahead, up to a limit, so the end of the connection is noticed while a request is worked on.
    private var arrived = Data()
    private var isReading = false
    private var hasEnded = false
    private var waiting: CheckedContinuation<Void, Never>?
    private var deadline: Task<Void, Never>?
    static let readAhead = 1024 * 1024
    private static let piece = 256 * 1024

    init(_ connection: NWConnection) { self.connection = connection }

    static func parameters(_ identity: DeviceSyncIdentity) throws -> NWParameters {
        guard let local = sec_identity_create(identity.identity) else { throw DeviceSyncIdentity.Unusable() }
        let tls = NWProtocolTLS.Options()
        let options = tls.securityProtocolOptions
        sec_protocol_options_set_min_tls_protocol_version(options, .TLSv13)
        sec_protocol_options_set_max_tls_protocol_version(options, .TLSv13)
        sec_protocol_options_set_local_identity(options, local)
        sec_protocol_options_set_peer_authentication_required(options, true)
        // Every connection shows its certificate anew.
        sec_protocol_options_set_tls_resumption_enabled(options, false)
        sec_protocol_options_set_tls_tickets_enabled(options, false)
        // There is no authority to ask. TLS proves that the other side owns its certificate, and whoever
        // uses the channel compares the fingerprint with the paired devices.
        sec_protocol_options_set_verify_block(options, { _, _, complete in complete(true) }, .main)
        let tcp = NWProtocolTCP.Options()
        tcp.enableKeepalive = true
        tcp.noDelay = true
        return NWParameters(tls: tls, tcp: tcp)
    }

    /// Waits for the handshake.
    func open() async throws {
        let limit = Task { [weak self] in
            try await Task.sleep(for: Self.connectTime)
            self?.failOpening()
        }
        defer { limit.cancel() }
        try await withCheckedThrowingContinuation { continuation in
            opening = continuation
            connection.stateUpdateHandler = { [weak self] state in
                MainActor.assumeIsolated { self?.stateChanged(state) }
            }
            connection.start(queue: .main)
        }
        guard fingerprint.isEmpty == false else {
            cancel()
            throw DeviceSyncFailure(String(localized: "The other device did not identify itself."))
        }
    }

    private func stateChanged(_ state: NWConnection.State) {
        switch state {
        case .ready:
            fingerprint = peerFingerprint()
            finishOpening(.success(()))
        case .waiting(let error):
            // Waits for a route or a permission, but nobody listens there means no.
            lastProblem = error
            if case .posix(.ECONNREFUSED) = error { failOpening() }
        case .failed(let error):
            lastProblem = error
            failOpening()
            cancel()
        case .cancelled:
            isClosed = true
            finishOpening(.failure(DeviceSyncFailure.closed))
        default: break
        }
    }

    private func failOpening() {
        guard opening != nil else { return }
        let failure = switch lastProblem {
        case .posix(.ECONNREFUSED): DeviceSyncFailure(String(localized: "Sync is not open on the other device."))
        case .dns: DeviceSyncFailure(String(localized: "There is no device with this name."))
        case .posix(.EPERM), .posix(.ENETDOWN), .posix(.EHOSTUNREACH):
            DeviceSyncFailure(String(localized: "The other device can't be reached. macOS may also be blocking it: check System Settings › Privacy & Security › Local Network."))
        default: DeviceSyncFailure(String(localized: "The other device does not answer. A firewall on either device may be blocking the connection."))
        }
        finishOpening(.failure(failure))
        cancel()
    }

    private func finishOpening(_ result: Result<Void, Error>) {
        opening?.resume(with: result)
        opening = nil
    }

    private func peerFingerprint() -> String {
        guard let metadata = connection.metadata(definition: NWProtocolTLS.definition) as? NWProtocolTLS.Metadata else { return "" }
        var leaf: Data?
        sec_protocol_metadata_access_peer_certificate_chain(metadata.securityProtocolMetadata) { certificate in
            // The first one is the device's own.
            if leaf == nil { leaf = SecCertificateCopyData(sec_certificate_copy_ref(certificate).takeRetainedValue()) as Data }
        }
        return leaf.map(DeviceSyncProtocol.sha256) ?? ""
    }

    /// The other side is still there.
    var isOpen: Bool { isClosed == false && hasEnded == false }

    /// However much it says, the connection ends then. Nil takes the limit back.
    func setDeadline(_ time: Duration?) {
        deadline?.cancel()
        deadline = time.map { time in
            Task { [weak self] in
                try? await Task.sleep(for: time)
                if Task.isCancelled == false { self?.cancel() }
            }
        }
    }

    /// Where the other side was reached.
    var address: String {
        guard case .hostPort(let host, _)? = connection.currentPath?.remoteEndpoint else { return "" }
        switch host {
        case .ipv4(let address): return "\(address)".components(separatedBy: "%")[0]
        case .ipv6(let address): return address.asIPv4.map { "\($0)" } ?? "\(address)"
        case .name(let name, _): return name
        @unknown default: return ""
        }
    }

    // MARK: Messages

    func send(_ message: DeviceSyncMessage, file: Data? = nil) async throws {
        guard isClosed == false else { throw DeviceSyncFailure.closed }
        var message = message
        if let file { message.size = file.count }
        let json = try JSONEncoder().encode(message)
        var data = withUnsafeBytes(of: UInt32(json.count).bigEndian) { Data($0) }
        data.append(json)
        try await send(data)
        // In pieces, so silence is noticed however long the whole takes.
        var rest = file?[...] ?? Data()[...]
        while rest.isEmpty == false {
            let piece = rest.prefix(1024 * 1024)
            rest = rest.dropFirst(piece.count)
            try await send(Data(piece))
        }
    }

    private func send(_ data: Data) async throws {
        try await limited(to: Self.silence) { done in
            self.connection.send(content: data, completion: .contentProcessed { error in
                done(error == nil ? .success(()) : .failure(DeviceSyncFailure.closed))
            })
        }
    }

    func receive(within limit: Duration = silence) async throws -> (message: DeviceSyncMessage, file: Data?) {
        let start = try await read(4, within: limit)
        let length = start.reduce(0) { $0 << 8 | Int($1) }
        guard length >= 2, length <= (isTrusted ? DeviceSyncProtocol.maximumMessage : DeviceSyncProtocol.maximumStrangerMessage) else {
            throw broken()
        }
        guard let message = try? JSONDecoder().decode(DeviceSyncMessage.self, from: try await read(length)) else { throw broken() }
        guard message.carriesFile else { return (message, nil) }
        guard isTrusted, let size = message.size, size > 0, size <= DeviceSyncProtocol.maximumFile else { throw broken() }
        // Each piece has the time of a message, however long the whole takes.
        var file = Data()
        while file.count < size { file += try await read(min(size - file.count, Self.piece)) }
        return (message, file)
    }

    private func broken() -> DeviceSyncFailure {
        cancel()
        return .unexpected
    }

    /// The time is for all of it: single bytes are no sign of life.
    private func read(_ count: Int, within limit: Duration = silence) async throws -> Data {
        var isSilent = false
        let timer = Task { [weak self] in
            try await Task.sleep(for: limit)
            isSilent = true
            self?.cancel()
        }
        defer { timer.cancel() }
        while arrived.count < count {
            guard isOpen else {
                cancel()
                throw isSilent ? DeviceSyncFailure.silent : .closed
            }
            readMore()
            await withCheckedContinuation { waiting = $0 }
        }
        let data = Data(arrived.prefix(count))
        arrived = Data(arrived.dropFirst(count))
        readMore()
        return data
    }

    private func readMore() {
        guard isReading == false, isOpen, arrived.count < Self.readAhead else { return }
        isReading = true
        connection.receive(minimumIncompleteLength: 1, maximumLength: Self.piece) { [weak self] content, _, isComplete, error in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.isReading = false
                if let content { self.arrived += content }
                if isComplete || error != nil || content == nil { self.hasEnded = true }
                self.wake()
                self.readMore()
            }
        }
    }

    private func wake() {
        waiting?.resume()
        waiting = nil
    }

    /// Closes the connection when nothing happens for too long, which also ends the wait.
    private func limited(to limit: Duration, _ start: (@escaping @Sendable (Result<Void, Error>) -> Void) -> Void) async throws {
        guard isClosed == false else { throw DeviceSyncFailure.closed }
        var isSilent = false
        let timer = Task { [weak self] in
            try await Task.sleep(for: limit)
            isSilent = true
            self?.cancel()
        }
        defer { timer.cancel() }
        do {
            try await withCheckedThrowingContinuation { continuation in start { continuation.resume(with: $0) } }
        } catch {
            cancel()
            throw isSilent ? DeviceSyncFailure.silent : error
        }
    }

    // MARK: The end

    /// After what was sent has left.
    func close() {
        guard isClosed == false else { return }
        isClosed = true
        deadline?.cancel()
        wake()
        let connection = connection
        connection.send(content: nil, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in
            // The other side reads the last message before the connection goes.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { connection.cancel() }
        })
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { connection.cancel() }
    }

    func cancel() {
        isClosed = true
        deadline?.cancel()
        connection.cancel()
        wake()
    }
}
#endif
