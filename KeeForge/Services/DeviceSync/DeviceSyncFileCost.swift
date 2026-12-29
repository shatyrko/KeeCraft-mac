#if os(macOS)
import Foundation

/// What opening a database file would cost, read from the part of it that anyone can write without
/// its key. A paired device may have been stolen: its file must not be able to use up this Mac.
struct DeviceSyncFileCost: Equatable {
    /// Argon2: bytes, times they are filled, threads.
    var memory: UInt64 = 0
    var rounds: UInt64 = 0
    var lanes: UInt64 = 0
    var aesRounds: UInt64 = 0

    private static let limit = Self(memory: 1 << 30, rounds: 0, lanes: 64, aesRounds: 500_000_000)
    private static let memoryTimesRounds: UInt64 = 16 << 30

    private var work: UInt64 {
        let (product, overflow) = memory.multipliedReportingOverflow(by: max(rounds, 1))
        return overflow ? .max : product
    }

    /// Within the limits, or no more than the database here takes already.
    static func isAcceptable(_ file: Data, current: Data) -> Bool {
        guard let cost = Self(file) else { return false }
        let own = Self(current) ?? Self()
        return cost.memory <= max(limit.memory, own.memory)
            && cost.work <= max(memoryTimesRounds, own.work)
            && cost.lanes <= max(limit.lanes, own.lanes)
            && cost.aesRounds <= max(limit.aesRounds, own.aesRounds)
    }

    init(memory: UInt64 = 0, rounds: UInt64 = 0, lanes: UInt64 = 0, aesRounds: UInt64 = 0) {
        self.memory = memory
        self.rounds = rounds
        self.lanes = lanes
        self.aesRounds = aesRounds
    }

    /// Nil for anything that is not a whole, readable header.
    init?(_ file: Data) {
        var reader = Reader(rest: file[...])
        guard reader.take(8).map({ Data($0) == DeviceSyncProtocol.databaseSignature }) == true,
              reader.number(2) != nil, let major = reader.number(2), major == 3 || major == 4 else { return nil }
        while true {
            guard let id = reader.number(1), let size = reader.number(major == 4 ? 4 : 2),
                  let content = reader.take(Int(size)) else { return nil }
            switch (id, major) {
            case (0, _): return
            case (6, 3):
                var value = Reader(rest: content)
                guard size == 8, let number = value.number(8) else { return nil }
                aesRounds = max(aesRounds, number)
            case (11, 4):
                guard readParameters(Reader(rest: content)) else { return nil }
            default: break
            }
        }
    }

    private mutating func readParameters(_ parameters: Reader) -> Bool {
        var reader = parameters
        guard reader.number(2) != nil else { return false }
        while true {
            guard let type = reader.number(1) else { return false }
            if type == 0 { return true }
            guard let nameSize = reader.number(4), let name = reader.take(Int(nameSize)),
                  let size = reader.number(4), let content = reader.take(Int(size)) else { return false }
            let field: WritableKeyPath<Self, UInt64>
            switch name {
            case Data("M".utf8): field = \.memory
            case Data("I".utf8): field = \.rounds
            case Data("P".utf8): field = \.lanes
            case Data("R".utf8): field = \.aesRounds
            default: continue
            }
            var value = Reader(rest: content)
            // UInt32, UInt64, Int32, Int64; anything else could be read differently elsewhere.
            let width: Int
            switch type {
            case 0x04, 0x0c: width = 4
            case 0x05, 0x0d: width = 8
            default: return false
            }
            guard content.count == width, let number = value.number(width) else { return false }
            if type == 0x0c, number > UInt64(Int32.max) { return false }
            if type == 0x0d, number > UInt64(Int64.max) { return false }
            // Given twice: the higher one counts.
            self[keyPath: field] = max(self[keyPath: field], number)
        }
    }

    private struct Reader {
        var rest: Data

        mutating func take(_ count: Int) -> Data? {
            guard count >= 0, count <= rest.count else { return nil }
            defer { rest = rest.dropFirst(count) }
            return rest.prefix(count)
        }

        mutating func number(_ size: Int) -> UInt64? {
            take(size)?.reversed().reduce(0) { $0 << 8 | UInt64($1) }
        }
    }
}
#endif
