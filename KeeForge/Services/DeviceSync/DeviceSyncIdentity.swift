#if os(macOS)
import CryptoKit
import Foundation
import Security

/// This Mac towards other devices: a P-256 key and a certificate it signed itself. The key stays in a
/// file only this app reads, not in the keychain: sync also answers while everything is locked, and
/// a build without an Apple team would be asked for the keychain after each update.
struct DeviceSyncIdentity: @unchecked Sendable {
    let certificate: Data
    let identity: SecIdentity
    var fingerprint: String { DeviceSyncProtocol.sha256(certificate) }

    struct Unusable: LocalizedError {
        var errorDescription: String? { String(localized: "This Mac's sync key can't be read or made.") }
    }

    private static let keyFile = "device.key"
    private static let certificateFile = "device.crt"

    /// Makes both files the first time. A damaged pair is not replaced: every paired device would
    /// silently stop knowing this one.
    static func load(from directory: URL) throws -> Self {
        let keyURL = directory.appendingPathComponent(keyFile)
        let certificateURL = directory.appendingPathComponent(certificateFile)
        let files = FileManager.default
        if files.fileExists(atPath: keyURL.path) || files.fileExists(atPath: certificateURL.path) {
            return try make(key: Data(contentsOf: keyURL), certificate: Data(contentsOf: certificateURL))
        }
        let key = P256.Signing.PrivateKey()
        let certificate = try selfSigned(key)
        let made = try make(key: key.x963Representation, certificate: certificate)
        try DeviceSyncStore.writePrivately(key.x963Representation, to: keyURL)
        do {
            try DeviceSyncStore.writePrivately(certificate, to: certificateURL)
        } catch {
            try? files.removeItem(at: keyURL)
            throw error
        }
        return made
    }

    private static func make(key: Data, certificate: Data) throws -> Self {
        let attributes = [kSecAttrKeyType: kSecAttrKeyTypeECSECPrimeRandom, kSecAttrKeyClass: kSecAttrKeyClassPrivate,
                          kSecAttrKeySizeInBits: 256] as CFDictionary
        guard let privateKey = SecKeyCreateWithData(key as CFData, attributes, nil),
              let parsed = SecCertificateCreateWithData(nil, certificate as CFData),
              let identity = SecIdentityCreate(nil, parsed, privateKey) else { throw Unusable() }
        return Self(certificate: certificate, identity: identity)
    }

    // MARK: The certificate

    private static func der(_ tag: UInt8, _ parts: Data...) -> Data {
        let content = parts.reduce(Data(), +)
        var length = Data()
        if content.count < 0x80 {
            length.append(UInt8(content.count))
        } else {
            let bytes = withUnsafeBytes(of: UInt32(content.count).bigEndian) { $0.drop { $0 == 0 } }
            length.append(0x80 | UInt8(bytes.count))
            length.append(contentsOf: bytes)
        }
        return Data([tag]) + length + content
    }

    /// X.509 version 3, valid for a hundred years. Its name says nothing about the person or the Mac:
    /// it can be seen before pairing.
    private static func selfSigned(_ key: P256.Signing.PrivateKey) throws -> Data {
        let ecdsaWithSHA256 = der(0x30, der(0x06, Data([0x2a, 0x86, 0x48, 0xce, 0x3d, 0x04, 0x03, 0x02])))
        let commonName = der(0x30, der(0x06, Data([0x55, 0x04, 0x03])), der(0x0c, Data("KeePass sync device".utf8)))
        let name = der(0x30, der(0x31, commonName))
        var serial = Data((0..<16).map { _ in UInt8.random(in: 0...255) })
        serial[0] = serial[0] & 0x7f | 0x40
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        func time(_ date: Date) -> Data {
            // Dates from 2050 on have four digits for the year.
            let isLate = Calendar(identifier: .gregorian).component(.year, from: date) >= 2050
            formatter.dateFormat = isLate ? "yyyyMMddHHmmss'Z'" : "yyMMddHHmmss'Z'"
            return der(isLate ? 0x18 : 0x17, Data(formatter.string(from: date).utf8))
        }
        let start = Date.now.addingTimeInterval(-24 * 3600)
        let certificate = der(0x30,
            der(0xa0, der(0x02, Data([2]))), der(0x02, serial), ecdsaWithSHA256, name,
            der(0x30, time(start), time(start.addingTimeInterval(100 * 365 * 24 * 3600))), name,
            key.publicKey.derRepresentation)
        let signature = try key.signature(for: certificate).derRepresentation
        return der(0x30, certificate, ecdsaWithSHA256, der(0x03, Data([0]), signature))
    }
}
#endif
