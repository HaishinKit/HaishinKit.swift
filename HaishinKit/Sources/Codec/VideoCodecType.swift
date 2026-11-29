import CoreMedia
import Foundation

/// A video bitstream identifier, independent of a codec implementation.
public struct VideoCodecType: RawRepresentable, Hashable, Codable, Sendable {
    public let rawValue: CMVideoCodecType
    public init(rawValue: CMVideoCodecType) { self.rawValue = rawValue }
    public static let h264 = Self(rawValue: kCMVideoCodecType_H264)
    public static let hevc = Self(rawValue: kCMVideoCodecType_HEVC)
    public static let av1 = Self(rawValue: kCMVideoCodecType_AV1)
    public static let vp8 = Self(rawValue: 0x76703038)
    public static let vp9 = Self(rawValue: kCMVideoCodecType_VP9)
}
