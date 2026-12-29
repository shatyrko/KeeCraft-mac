#if os(macOS)
import XCTest
@testable import KeeForge

@MainActor
final class DeviceSyncTests: XCTestCase {
    private var directory: URL!

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("DeviceSyncTests-\(UUID().uuidString)")
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: directory)
    }

    // MARK: - Protocol

    /// Both devices have to come to the same words from the same bytes.
    func testTheCommitAndTheCodeAreTheProtocols() {
        func bytes(_ value: UInt8) -> Data { Data(repeating: value, count: 32) }
        XCTAssertEqual(DeviceSyncProtocol.commit(nonce: bytes(0x33)), "b92e95dc243cad0ef6440af2eb676e93c5fa08d80425735df6b6b62d74c700c6")
        XCTAssertEqual(DeviceSyncProtocol.code(initiator: bytes(0x11), responder: bytes(0x22), initiatorNonce: bytes(0x33),
                                               responderNonce: bytes(0x44)), "848 518")
        XCTAssertNotEqual(DeviceSyncProtocol.code(initiator: bytes(0x22), responder: bytes(0x11), initiatorNonce: bytes(0x33),
                                                  responderNonce: bytes(0x44)), "848 518", "The sides are not interchangeable")
    }

    func testHexReadsOnlyWholeBytes() {
        XCTAssertEqual(DeviceSyncProtocol.data(hex: "00ffA0"), Data([0, 255, 160]))
        XCTAssertEqual(DeviceSyncProtocol.hex(Data([0, 255, 160])), "00ffa0")
        for text in ["0", "0g", "é0", " 1"] { XCTAssertNil(DeviceSyncProtocol.data(hex: text), text) }
    }

    func testTheLastCommonVersionTellsWhoChanged() {
        XCTAssertEqual(DeviceSyncProtocol.compare(here: "a", there: "a", base: nil), .upToDate)
        XCTAssertEqual(DeviceSyncProtocol.compare(here: "a", there: "b", base: "a"), .newerThere)
        XCTAssertEqual(DeviceSyncProtocol.compare(here: "b", there: "a", base: "a"), .newerHere)
        XCTAssertEqual(DeviceSyncProtocol.compare(here: "b", there: "c", base: "a"), .changedOnBoth)
        XCTAssertEqual(DeviceSyncProtocol.compare(here: "b", there: "c", base: nil), .changedOnBoth, "Never guessed")
    }

    func testAStrangersNameIsShortAndPrintable() {
        XCTAssertEqual(DeviceSyncProtocol.shownName("Lap\u{202E}top\n"), "Laptop")
        XCTAssertEqual(DeviceSyncProtocol.shownName(String(repeating: "x", count: 500)).count, 60)
        for name in [nil, "", "  ", "\u{200B}"] { XCTAssertEqual(DeviceSyncProtocol.shownName(name), String(localized: "Unnamed device")) }
    }

    // MARK: - File cost

    private func header(_ parameters: [(type: UInt8, name: String, value: [UInt8])]) -> Data {
        func size(_ count: Int) -> [UInt8] { withUnsafeBytes(of: UInt32(count).littleEndian) { Array($0) } }
        var map: [UInt8] = [0, 1]
        for (type, name, value) in parameters { map += [type] + size(name.utf8.count) + Array(name.utf8) + size(value.count) + value }
        map.append(0)
        return DeviceSyncProtocol.databaseSignature + Data([0, 0, 4, 0] + [11] + size(map.count) + map + [0] + size(0))
    }

    private func long(_ value: UInt64) -> [UInt8] { withUnsafeBytes(of: value.littleEndian) { Array($0) } }

    func testAFileThatWouldUseUpTheMacIsRefused() {
        let usual = header([(5, "M", long(64 << 20)), (5, "I", long(10)), (4, "P", [2, 0, 0, 0])])
        XCTAssertEqual(DeviceSyncFileCost(usual), DeviceSyncFileCost(memory: 64 << 20, rounds: 10, lanes: 2))
        XCTAssertTrue(DeviceSyncFileCost.isAcceptable(usual, current: usual))
        let greedy = [
            header([(5, "M", long(8 << 30)), (5, "I", long(1))]),
            header([(5, "M", long(1 << 30)), (5, "I", long(1000))]),
            header([(5, "M", long(1 << 40)), (5, "I", long(1 << 40))]),
            header([(5, "R", long(1 << 40))]),
            header([(5, "M", long(8 << 30)), (5, "M", long(1))]),
        ]
        for file in greedy { XCTAssertFalse(DeviceSyncFileCost.isAcceptable(file, current: usual)) }
        XCTAssertTrue(DeviceSyncFileCost.isAcceptable(greedy[0], current: greedy[0]), "No more than the database here takes already")
    }

    func testAnUnreadableHeaderIsRefused() {
        let usual = header([(5, "M", long(1 << 20))])
        let unreadable = [Data(), Data("not a database".utf8), usual.prefix(20), usual.dropFirst(),
                          header([(0x42, "M", long(1))]), header([(5, "M", [1, 2])]), header([(0x0d, "M", long(.max))])]
        for file in unreadable {
            XCTAssertNil(DeviceSyncFileCost(Data(file)))
            XCTAssertFalse(DeviceSyncFileCost.isAcceptable(Data(file), current: usual))
        }
    }

    // MARK: - Store

    func testTheStoreRemembersAndIsPrivate() throws {
        let store = DeviceSyncStore(directory: directory)
        let database = UUID()
        store.savePeer(.init(id: "aa", name: "Laptop", address: "laptop.local", port: 47823))
        store.saveVault(.init(databaseID: database, vaultID: "v", mode: .internal))
        store.setBase(peer: "aa", vault: "v", to: "1")
        store.remember(vault: "v", "1")

        let again = DeviceSyncStore(directory: directory)
        XCTAssertEqual(again.peer("aa")?.name, "Laptop")
        XCTAssertEqual(again.internalVault("v")?.databaseID, database)
        XCTAssertEqual(again.base(peer: "aa", vault: "v"), "1")
        XCTAssertTrue(again.wasHere(vault: "v", "1"))
        XCTAssertTrue(again.belongsToOther(than: "other", "1"))
        let file = directory.appendingPathComponent("sync.json").path
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: file)[.posixPermissions] as? Int, 0o600)

        again.removePeer("aa")
        XCTAssertNil(again.base(peer: "aa", vault: "v"), "A device paired again starts afresh")
        XCTAssertEqual(again.vault(for: UUID()).mode, .off)
    }

    func testADamagedStoreIsLeftAsItIs() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appendingPathComponent("sync.json")
        try Data("{".utf8).write(to: file)
        let store = DeviceSyncStore(directory: directory)
        XCTAssertTrue(store.isDamaged)
        store.savePeer(.init(id: "aa", name: "Laptop", address: "", port: 1))
        XCTAssertEqual(try Data(contentsOf: file), Data("{".utf8))
    }

    func testBackupsKeepTheLastTenAndTheFirstOfEachDay() throws {
        let now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-12-29T12:00:00Z"))
        let today = (0..<15).map { String(format: "p-20261229-1000%02d-000.kdbx", $0) }
        let earlier = ["p-20261228-080000-000.kdbx", "p-20261228-090000-000.kdbx", "p-20261001-080000-000.kdbx"]
        let kept = DeviceSyncStore.keptNames(today + earlier, prefix: "p-", now: now)
        XCTAssertEqual(kept, Set(today.suffix(10) + [today[0], earlier[0]]))
    }
}
#endif
