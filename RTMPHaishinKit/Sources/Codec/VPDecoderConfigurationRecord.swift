import CoreMedia
import Foundation

/// The version-1 vpcC payload used by Enhanced RTMP, including version and flags.
/// This path supports VP8 and VP9 profile 0, 8-bit 4:2:0 only.
struct VPDecoderConfigurationRecord {
    let data: Data
    init?(data: Data) {
        let bytes = [UInt8](data)
        guard bytes.count == 12, Array(bytes.prefix(4)) == [1, 0, 0, 0],
              bytes[4] == 0, [0, 10, 11, 20, 21, 30, 31, 40, 41, 50, 51, 52, 60, 61, 62].contains(Int(bytes[5])),
              bytes[6] >> 4 == 8, (bytes[6] >> 1) & 7 <= 1, bytes[9] != 0,
              bytes[8] != 16, bytes[8] != 18, // PQ and HLG are outside this SDR path.
              bytes[10] == 0, bytes[11] == 0 else { return nil }
        self.data = Data(bytes)
    }

    func makeFormatDescription(codec: RTMPVideoFourCC, inBand: Data) -> CMFormatDescription? {
        guard codec == .vp8 || codec == .vp9,
              codec != .vp8 || (data[6] & 1) == 0, // VP8 libvpx output cannot preserve container-only full range.
              let size = Self.dimensions(codec: codec, data: inBand) else { return nil }
        var result: CMVideoFormatDescription?
        let extensions = [kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms: ["vpcC": data]] as CFDictionary
        guard CMVideoFormatDescriptionCreate(allocator: nil, codecType: codec.rawValue,
            width: Int32(size.width), height: Int32(size.height), extensions: extensions,
            formatDescriptionOut: &result) == noErr else { return nil }
        return result
    }

    private static func dimensions(codec: RTMPVideoFourCC, data: Data) -> (width: Int, height: Int)? {
        let bytes = [UInt8](data)
        if codec == .vp8 {
            guard bytes.count >= 10, bytes[0] & 1 == 0, (bytes[0] >> 1) & 7 <= 3,
                  Array(bytes[3..<6]) == [0x9D, 0x01, 0x2A] else { return nil }
            let width = (Int(bytes[6]) | Int(bytes[7]) << 8) & 0x3FFF
            let height = (Int(bytes[8]) | Int(bytes[9]) << 8) & 0x3FFF
            return width > 0 && height > 0 ? (width, height) : nil
        }
        var bits = VPHeaderBitReader(bytes: bytes)
        guard bits.read(2) == 2, bits.read(1) == 0, bits.read(1) == 0, // frame marker, profile 0
              bits.read(1) == 0, bits.read(1) == 0, // no show-existing; keyframe
              bits.read(1) != nil, bits.read(1) != nil,
              bits.read(24) == 0x498342,
              let colourSpace = bits.read(3), colourSpace != 7,
              bits.read(1) != nil,
              let width = bits.read(16), let height = bits.read(16) else { return nil }
        return (width + 1, height + 1)
    }
}
