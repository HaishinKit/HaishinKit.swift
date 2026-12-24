import Foundation

struct VPHeaderBitReader {
    let bytes: [UInt8]
    var position = 0
    mutating func read(_ count: Int) -> Int? {
        guard count >= 0, count <= bytes.count * 8 - position else { return nil }
        var value = 0
        for _ in 0..<count {
            value = (value << 1) | Int((bytes[position / 8] >> (7 - position % 8)) & 1)
            position += 1
        }
        return value
    }
}
