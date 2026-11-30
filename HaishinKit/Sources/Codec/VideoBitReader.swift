import Foundation

/// Reads bounded fields from a parameter-set RBSP (without its NAL header).
struct VideoBitReader {
    private let bytes: [UInt8]
    private var position = 0

    init(_ data: Data) {
        var result: [UInt8] = []
        var zeros = 0
        for byte in data {
            if zeros >= 2 && byte == 3 { zeros = 0; continue }
            result.append(byte)
            zeros = byte == 0 ? zeros + 1 : 0
        }
        bytes = result
    }

    mutating func read(_ count: Int) -> UInt64? {
        guard count >= 0, count <= 64, position <= bytes.count * 8 - count else { return nil }
        var value: UInt64 = 0
        for _ in 0..<count {
            value = (value << 1) | UInt64((bytes[position / 8] >> (7 - position % 8)) & 1)
            position += 1
        }
        return value
    }

    mutating func skip(_ count: Int) -> Bool {
        guard count >= 0, position <= bytes.count * 8 - count else { return false }
        position += count
        return true
    }

    mutating func unsignedExpGolomb() -> Int? {
        var zeros = 0
        while true {
            guard let bit = read(1), zeros <= 30 else { return nil }
            if bit == 1 { break }
            zeros += 1
        }
        guard let suffix = read(zeros) else { return nil }
        return (1 << zeros) - 1 + Int(suffix)
    }

    mutating func signedExpGolomb() -> Int? {
        guard let value = unsignedExpGolomb() else { return nil }
        return value % 2 == 0 ? -(value / 2) : (value + 1) / 2
    }
}
