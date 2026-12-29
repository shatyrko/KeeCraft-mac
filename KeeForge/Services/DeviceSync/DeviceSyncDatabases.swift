#if os(macOS)
import Foundation

/// Whether a received file can take the place of a database's own.
enum DeviceSyncVerdict: Sendable {
    case fits, otherKey, otherDatabase
}

/// What syncing needs from the databases.
@MainActor
protocol DeviceSyncDatabases: AnyObject {
    /// Nil once it was removed from the list.
    func name(of databaseID: UUID) -> String?
    /// Has changes that are not in its file yet, or something is being edited.
    func isBusy(_ databaseID: UUID) -> Bool
    func read(_ databaseID: UUID) async throws -> (data: Data, modified: Date?)
    /// Keeps a copy of the file, then replaces it in one step, unless it is no longer the expected one.
    func replace(_ databaseID: UUID, with data: Data, expected sha256: String) async throws
    /// Whether the open database's key opens the file, and the same database is in it. A locked one
    /// cannot know and says yes.
    func judge(_ databaseID: UUID, _ data: Data) async -> DeviceSyncVerdict
    /// Merges the other copy into the open database and saves it. False: the person said no.
    func merge(_ databaseID: UUID, _ data: Data) async throws -> Bool
    /// Shows the replaced file, if the database is open.
    func reload(_ databaseID: UUID) async
}

/// The databases of KeeForge's own list: files on this Mac. One on a server is synced by that already.
@MainActor
final class DeviceSyncOpenDatabases: DeviceSyncDatabases {
    private let sessionStore: DatabaseSessionStore
    private let references: @MainActor () -> [DatabaseReference]
    private let backups: URL
    /// Shows what a merge would change here, and asks.
    var confirmMerge: @MainActor (String, KDBXMerger.Summary) async -> Bool = { _, _ in false }

    init(sessionStore: DatabaseSessionStore, backups: URL, references: @escaping @MainActor () -> [DatabaseReference]) {
        self.sessionStore = sessionStore
        self.backups = backups
        self.references = references
    }

    private func reference(_ id: UUID) throws -> DatabaseReference {
        guard let reference = references().first(where: { $0.id == id && $0.isCloudBacked == false }) else {
            throw CocoaError(.fileNoSuchFile)
        }
        return reference
    }

    func name(of databaseID: UUID) -> String? { try? reference(databaseID).titleName }

    func isBusy(_ databaseID: UUID) -> Bool { sessionStore.session(for: databaseID)?.isBusyForDeviceSync ?? false }

    func read(_ databaseID: UUID) async throws -> (data: Data, modified: Date?) {
        let reference = try reference(databaseID)
        return try await CoordinatedFileReader.performBlocking(timeout: .seconds(30)) {
            try Self.withFile(of: reference) { url in
                (try CoordinatedFileReader.readData(from: url),
                 try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
            }
        }
    }

    private nonisolated static func withFile<T>(of reference: DatabaseReference, _ body: (URL) throws -> T) throws -> T {
        guard case .available(let url)? = DatabaseListStore.locateDatabaseFile(for: reference, renewBookmark: false) else {
            throw CocoaError(.fileNoSuchFile)
        }
        let hasScope = url.startAccessingSecurityScopedResource()
        defer { if hasScope { url.stopAccessingSecurityScopedResource() } }
        return try body(url)
    }

    func replace(_ databaseID: UUID, with data: Data, expected: String) async throws {
        let reference = try reference(databaseID)
        if reference.isReadOnly { throw SaveError.databaseIsReadOnly }
        let backups = backups
        try await Task.detached(priority: .userInitiated) {
            try Self.withFile(of: reference) { url in
                let changed = DeviceSyncFailure(String(localized: "The file changed meanwhile."), code: "changed")
                let current = try CoordinatedFileReader.readData(from: url)
                guard DeviceSyncProtocol.sha256(current) == expected else { throw changed }
                try DeviceSyncStore.backUp(current, of: databaseID, in: backups)
                switch try LocalDatabaseSaver.replaceFileAtomically(data, at: url, expectedSHA512: FileDigest.sha512(current)) {
                case .changed: throw changed
                case .indeterminate:
                    guard try CoordinatedFileReader.readData(from: url) == data else { throw CocoaError(.fileWriteUnknown) }
                default: break
                }
            }
        }.value
    }

    func judge(_ databaseID: UUID, _ data: Data) async -> DeviceSyncVerdict {
        await sessionStore.session(for: databaseID)?.judgeDeviceFile(data) ?? .fits
    }

    func reload(_ databaseID: UUID) async {
        await sessionStore.session(for: databaseID)?.adoptChangedLocalFileIfPossible()
    }

    /// Starts from the file on disk, which is what the other side was compared with. When the session
    /// is just reading a new version of it, the merge waits for that.
    private func prepareMerge(of data: Data, into session: DatabaseViewModel) async throws -> DatabaseViewModel.PreparedFileMerge {
        var attempts = 0
        while true {
            await session.adoptChangedLocalFileIfPossible()
            do {
                return try await session.prepareFileMerge(encryptedData: data)
            } catch DatabaseViewModel.FileMergeFailure.databaseChanged where attempts < 3 {
                attempts += 1
                try await Task.sleep(for: .milliseconds(300))
            }
        }
    }

    func merge(_ databaseID: UUID, _ data: Data) async throws -> Bool {
        let reference = try reference(databaseID)
        guard let session = sessionStore.session(for: databaseID), session.state == .unlocked else {
            throw DeviceSyncFailure(String(localized: "Both copies changed. Unlock “\(reference.titleName)” on this Mac to merge them."))
        }
        do {
            let prepared = try await prepareMerge(of: data, into: session)
            guard prepared.isUnrelated == false else { throw DeviceSyncFailure.unexpected }
            // Saved even without a change: the other device refuses a file that it had before.
            if prepared.summary.hasChanges {
                guard await confirmMerge(reference.titleName, prepared.summary) else { return false }
            }
            try DeviceSyncStore.backUp(await read(databaseID).data, of: databaseID, in: backups)
            switch try await session.commitFileMerge(prepared) {
            case .saved: return true
            case .awaitingConflictResolution:
                throw DeviceSyncFailure(String(localized: "The merged database is not saved yet, because its file changed meanwhile. Resolve the save conflict in its window, then sync again."))
            case .saveFailed(let message):
                throw DeviceSyncFailure(String(localized: "The changes were merged but not saved: \(message)"))
            }
        } catch DatabaseViewModel.FileMergeFailure.keyRequired {
            throw DeviceSyncFailure.differentKey
        } catch DatabaseViewModel.FileMergeFailure.unreadable(let message) {
            throw DeviceSyncFailure(message)
        } catch is DatabaseViewModel.FileMergeFailure {
            throw DeviceSyncFailure(String(localized: "This database changed or was locked in the meantime. Try again."))
        }
    }
}
#endif
