struct AOMAV1BitReader {
    let bytes: [UInt8]
    var position = 0
    mutating func read(_ count: Int) throws -> Int {
        guard count <= bytes.count * 8 - position else { throw AOMVideoCodecError.unsupportedFormat }
        var value = 0
        for _ in 0..<count {
            value = (value << 1) | Int((bytes[position / 8] >> (7 - position % 8)) & 1)
            position += 1
        }
        return value
    }
    mutating func skipUVLC() throws {
        for count in 0..<32 {
            if try read(1) != 0 { _ = try read(count); return }
        }
    }
}
