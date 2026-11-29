import CoreMedia
import Foundation

/// A video bitstream identifier independent of its encoder, decoder, or transport.
/// Creating an identifier does not establish runtime support; consult a registry's capabilities.
public struct VideoCodecType: RawRepresentable, Hashable, Codable, Sendable {
    /// The Core Media codec subtype, represented as a FourCC value.
    public let rawValue: CMVideoCodecType

    /// Creates an identifier, including identifiers supplied by custom factories.
    /// - Parameter rawValue: The Core Media subtype. This initializer does not validate availability.
    public init(rawValue: CMVideoCodecType) { self.rawValue = rawValue }

    /// H.264/AVC, identified by `avc1`.
    public static let h264 = Self(rawValue: kCMVideoCodecType_H264)
    /// H.265/HEVC, identified by `hvc1`.
    public static let hevc = Self(rawValue: kCMVideoCodecType_HEVC)
    /// AV1, identified by `av01`.
    public static let av1 = Self(rawValue: kCMVideoCodecType_AV1)
    /// VP8, identified by `vp08`; a software factory is required by this registry.
    public static let vp8 = Self(rawValue: 0x76703038)
    /// VP9, identified by `vp09`; a software factory is required by this registry.
    public static let vp9 = Self(rawValue: kCMVideoCodecType_VP9)
}
