#if os(macOS)
import Foundation

/// What this Mac knows about syncing: the paired devices, how each database is synced, and which
/// version a device and this one last had in common. One private file, and the backups beside it.
@MainActor
final class DeviceSyncStore {
    enum Mode: String, Codable, CaseIterable, Sendable {
        case off
        /// KeeForge talks to the paired devices.
        case `internal`
        /// Syncthing or another program moves the file.
        case external
    }

    struct Peer: Codable, Identifiable, Equatable, Sendable {
        /// The fingerprint of its certificate; the rest are hints.
        let id: String
        var name: String
        var address: String
        var port: UInt16
    }

    struct Vault: Codable, Equatable, Sendable {
        let databaseID: UUID
        /// Of the root group, the same in every copy; known once the database was open.
        var vaultID: String?
        var mode: Mode
    }

    private struct Contents: Codable {
        var name: String?
        var peers: [Peer] = []
        var vaults: [Vault] = []
        var bases: [String: String] = [:]
        /// SHA-256 of the files each database had here, oldest first.
        var history: [String: [String]]?
    }

    nonisolated static let keptBackups = 10
    nonisolated static let keptDays = 30
    static let keptHistory = 300
    let directory: URL
    private var contents = Contents()
    /// The file was there but could not be read, so it is not written over.
    private(set) var isDamaged = false
    var onWriteFailure: (Error) -> Void = { _ in }

    static var defaultDirectory: URL {
        let base = AppGroupContainer.isRedirectedForTesting ? AppGroupContainer.url
            : FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("DeviceSync", isDirectory: true)
    }

    init(directory: URL = DeviceSyncStore.defaultDirectory) {
        self.directory = directory
        guard FileManager.default.fileExists(atPath: file.path) else { return }
        do {
            contents = try JSONDecoder().decode(Contents.self, from: Data(contentsOf: file))
        } catch {
            isDamaged = true
        }
    }

    private var file: URL { directory.appendingPathComponent("sync.json") }

    private func save() {
        guard isDamaged == false else { return }
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try Self.writePrivately(encoder.encode(contents), to: file)
        } catch {
            onWriteFailure(error)
        }
    }

    /// Whole or not at all, and only for this user.
    nonisolated static func writePrivately(_ data: Data, to url: URL) throws {
        let files = FileManager.default
        let directory = url.deletingLastPathComponent()
        try files.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let staged = directory.appendingPathComponent(".\(UUID().uuidString)")
        guard files.createFile(atPath: staged.path, contents: data, attributes: [.posixPermissions: 0o600]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        guard rename(staged.path, url.path) == 0 else {
            let code = POSIXErrorCode(rawValue: errno) ?? .EIO
            try? files.removeItem(at: staged)
            throw POSIXError(code)
        }
    }

    // MARK: This Mac

    var deviceName: String {
        get { contents.name ?? DeviceSyncProtocol.shownName(Host.current().localizedName) }
        set {
            let name = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
            contents.name = name.isEmpty ? nil : DeviceSyncProtocol.shownName(name)
            save()
        }
    }

    // MARK: Devices

    var peers: [Peer] { contents.peers }
    func peer(_ id: String?) -> Peer? { contents.peers.first { $0.id == id } }

    func savePeer(_ peer: Peer) {
        if let index = contents.peers.firstIndex(where: { $0.id == peer.id }) {
            contents.peers[index] = peer
        } else {
            contents.peers.append(peer)
        }
        save()
    }

    func removePeer(_ id: String) {
        contents.peers.removeAll { $0.id == id }
        contents.bases = contents.bases.filter { $0.key.hasPrefix("\(id)/") == false }
        save()
    }

    // MARK: Databases

    var vaults: [Vault] { contents.vaults }
    func vault(for databaseID: UUID) -> Vault { contents.vaults.first { $0.databaseID == databaseID } ?? Vault(databaseID: databaseID, mode: .off) }

    /// The one database that is offered under this ID.
    func internalVault(_ vaultID: String?) -> Vault? {
        guard let vaultID else { return nil }
        return contents.vaults.first { $0.mode == .internal && $0.vaultID == vaultID }
    }

    func saveVault(_ vault: Vault) {
        contents.vaults.removeAll { $0.databaseID == vault.databaseID }
        if vault.mode != .off || vault.vaultID != nil { contents.vaults.append(vault) }
        save()
    }

    // MARK: The last common version

    func base(peer: String, vault: String) -> String? { contents.bases["\(peer)/\(vault)"] }

    func setBase(peer: String, vault: String, to sha256: String) {
        guard base(peer: peer, vault: vault) != sha256 else { return }
        contents.bases["\(peer)/\(vault)"] = sha256
        save()
    }

    // MARK: Earlier versions

    /// If one of these comes back it is old, whatever the other device says.
    func remember(vault: String, _ sha256: String) {
        var known = contents.history?[vault] ?? []
        guard known.last != sha256 else { return }
        known.removeAll { $0 == sha256 }
        known.append(sha256)
        contents.history = (contents.history ?? [:]).merging([vault: known.suffix(Self.keptHistory)]) { $1 }
        save()
    }

    func wasHere(vault: String, _ sha256: String) -> Bool { contents.history?[vault]?.contains(sha256) ?? false }

    func belongsToOther(than vault: String, _ sha256: String) -> Bool {
        contents.history?.contains { $0.key != vault && $0.value.contains(sha256) } ?? false
    }

    // MARK: Backups

    nonisolated static func backUp(_ data: Data, of databaseID: UUID, in directory: URL) throws {
        let folder = directory.appendingPathComponent("Backups", isDirectory: true)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyyMMdd-HHmmss-SSS"
        let prefix = "\(databaseID.uuidString)-"
        try writePrivately(data, to: folder.appendingPathComponent("\(prefix)\(formatter.string(from: .now)).kdbx"))
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.hasPrefix(prefix) }.sorted(by: >)
        for name in names where keptNames(names, prefix: prefix, now: .now).contains(name) == false {
            try? FileManager.default.removeItem(at: folder.appendingPathComponent(name))
        }
    }

    /// The last ones, and the first one of each day: many in a row cannot push out the last good one.
    nonisolated static func keptNames(_ names: [String], prefix: String, now: Date) -> Set<String> {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyyMMdd"
        let oldest = formatter.string(from: now.addingTimeInterval(-Double(keptDays) * 24 * 3600))
        let sorted = names.sorted()
        var kept = Set(sorted.suffix(keptBackups)), days = Set<String>()
        for name in sorted {
            let day = String(name.dropFirst(prefix.count).prefix(8))
            if day >= oldest, days.insert(day).inserted { kept.insert(name) }
        }
        return kept
    }
}
#endif
