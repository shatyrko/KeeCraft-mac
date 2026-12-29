#if os(macOS)
import CryptoKit
import Foundation

/// The words of the sync protocol, version 1, which KeeWarden on Linux speaks too. What they mean is
/// written down in the protocol's description; change that first.
enum DeviceSyncProtocol {
    static let version = 1
    static let port: UInt16 = 47823
    static let serviceType = "_kdbx-sync._tcp"
    static let idStartLength = 16
    static let maximumMessage = 1024 * 1024
    static let maximumStrangerMessage = 16 * 1024
    static let maximumFile = 256 * 1024 * 1024
    static let nonceSize = 32
    static let databaseSignature = Data([0x03, 0xd9, 0xa2, 0x9a, 0x67, 0xfb, 0x4b, 0xb5])

    static func hex(_ data: some Sequence<UInt8>) -> String {
        data.map { String(format: "%02x", $0) }.joined()
    }

    static func data(hex: String) -> Data? {
        let digits = Array(hex.utf8)
        guard digits.count.isMultiple(of: 2) else { return nil }
        var data = Data(capacity: digits.count / 2)
        for index in stride(from: 0, to: digits.count, by: 2) {
            guard let high = Character(UnicodeScalar(digits[index])).hexDigitValue,
                  let low = Character(UnicodeScalar(digits[index + 1])).hexDigitValue else { return nil }
            data.append(UInt8(high * 16 + low))
        }
        return data
    }

    static func sha256(_ data: Data) -> String { hex(SHA256.hash(data: data)) }

    static func commit(nonce: Data) -> String { sha256(Data("kdbx-sync commit v1".utf8) + nonce) }

    /// The six digits both people compare. Fingerprints and nonces are raw bytes.
    static func code(initiator: Data, responder: Data, initiatorNonce: Data, responderNonce: Data) -> String {
        let hash = SHA256.hash(data: Data("kdbx-sync code v1".utf8) + initiator + responder + initiatorNonce + responderNonce)
        let number = hash.prefix(8).reduce(UInt64(0)) { $0 << 8 | UInt64($1) } % 1_000_000
        let digits = String(format: "%06d", Int(number))
        return "\(digits.prefix(3)) \(digits.suffix(3))"
    }

    /// A stranger's name ends up on the screen.
    static func shownName(_ name: String?) -> String {
        let printable = (name ?? "").prefix(60).unicodeScalars.filter {
            switch $0.properties.generalCategory {
            case .control, .format, .surrogate, .privateUse, .unassigned, .lineSeparator, .paragraphSeparator: false
            default: true
            }
        }
        let shown = String(String.UnicodeScalarView(printable)).trimmingCharacters(in: .whitespaces)
        return shown.isEmpty ? String(localized: "Unnamed device") : shown
    }

    /// How this copy, the other one and the last common one relate.
    enum State: Equatable {
        case upToDate, newerThere, newerHere, changedOnBoth
    }

    static func compare(here: String, there: String, base: String?) -> State {
        if here == there { return .upToDate }
        if here == base { return .newerThere }
        return there == base ? .newerHere : .changedOnBoth
    }
}

/// Every message of the protocol. Which fields are set depends on the type; unknown ones are ignored.
struct DeviceSyncMessage: Codable, Sendable, Equatable {
    struct Vault: Codable, Sendable, Equatable {
        var id: String
        var name: String?
        var sha256: String
        var size: Int?
        var modified: String?
        var busy: Bool?
    }

    var type: String
    var versions: [Int]?
    var app: String?
    var name: String?
    var port: Int?
    var commit: String?
    var nonce: String?
    var id: String?
    var sha256: String?
    var expected: String?
    var size: Int?
    var vaults: [Vault]?
    var code: String?
    var message: String?

    init(_ type: String) { self.type = type }

    static func error(_ code: String, _ text: String = "") -> Self {
        var message = Self("error")
        message.code = code
        message.message = text
        return message
    }

    /// Only these two carry a file; "size" elsewhere is information.
    var carriesFile: Bool { type == "file" || type == "put" }
}

/// Why a sync or a pairing ended without its result, in words for the person.
struct DeviceSyncFailure: LocalizedError, Equatable {
    /// The other device's code, where it said one.
    var code: String?
    var text: String
    var errorDescription: String? { text }

    init(_ text: String, code: String? = nil) {
        self.text = text
        self.code = code
    }

    /// The text of the other side is not shown: it is not ours.
    init(remote code: String?) {
        self.code = code
        text = switch code {
        case "version": String(localized: "The other device uses a different version of sync.")
        case "pairing": String(localized: "The other device does not accept pairing now. Open its Sync page and try again.")
        case "declined": String(localized: "Pairing was canceled on the other device.")
        case "not-paired": String(localized: "The other device no longer knows this one. Remove it here and pair again.")
        case "unknown-vault": Self.notShared.text
        case "busy": String(localized: "The database has unsaved changes on the other device. Save them there first.")
        case "syncing": String(localized: "The other device is syncing this database right now.")
        case "different-key": Self.differentKey.text
        case "outdated": String(localized: "The other device had this version before.")
        case "invalid": String(localized: "The other device refused the file: it may be damaged, belong to another database or be too costly to open.")
        default: String(localized: "The other device could not finish this.")
        }
    }

    static let unexpected = Self(String(localized: "The other device sent something unexpected."))
    static let closed = Self(String(localized: "The other device closed the connection."))
    static let silent = Self(String(localized: "The other device does not answer."))
    static let version = Self(remote: "version")
    static let notShared = Self(String(localized: "Sync is not turned on for this database on both devices."))
    static let differentKey = Self(String(localized: "The master password is not the same on both devices."))
    static let keepsChanging = Self(String(localized: "The database keeps changing on the other device. Try again later."))
    static let notAcceptable = Self(String(localized: "The other device sent a file that is damaged, belongs to another database or is too costly to open. Nothing was changed."))
    static let busyHere = Self(String(localized: "Save or cancel what you are editing first."))
}
#endif
