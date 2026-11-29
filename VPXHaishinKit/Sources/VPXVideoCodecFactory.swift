import CoreMedia
import HaishinKit

/// Registers optional 8-bit VP8 and VP9 strategies once for the application.
public struct VPXVideoCodecFactory: VideoCodecFactory {
    /// Stable application-wide selection identifier: `vpx`.
    public let identifier = "vpx"
    /// 8-bit VP8 and VP9 profile-0 encode/decode support; does not imply transport support.
    public let capabilities = VideoCodecCapabilities(encoding: [.vp8, .vp9], decoding: [.vp8, .vp9])
    /// Creates a stateless registration factory without allocating a native codec.
    public init() {}
    /// Creates an independent VP8 or VP9 strategy; confine the result to one serial executor.
    /// - Parameters:
    ///   - codec: VP8 or VP9; other formats are rejected.
    ///   - operation: Encoding of 8-bit SDR images or decoding of matching compressed packets.
    ///   - configuration: Encoder controls, including input conversion dimensions; ignored for decoding.
    /// - Returns: A fresh `VideoCodecConvertible` implementation owning its native resources.
    /// - Throws: `VideoCodecError.unsupportedCodec` for another format, or a configuration/native setup error.
    public func make(_ codec: VideoCodecType, operation: VideoCodecOperation,
                     configuration: VideoCodecConfiguration) throws -> any VideoCodecConvertible {
        let format: VPXVideoCodecSettings.Format
        switch codec {
        case .vp8: format = .vp8
        case .vp9: format = .vp9
        default: throw VideoCodecError.unsupportedCodec
        }
        return try VPXCodec(format: format, operation: operation, configuration: configuration)
    }
}
