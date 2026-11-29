import CoreMedia
import HaishinKit

/// Registers optional 8-bit VP8 and VP9 strategies once for the application.
public struct VPXVideoCodecFactory: VideoCodecFactory {
    public let identifier = "vpx"
    public let capabilities = VideoCodecCapabilities(encoding: [.vp8, .vp9], decoding: [.vp8, .vp9])
    public init() {}
    public func make(_ codec: VideoCodecType, operation: VideoCodecOperation,
                     configuration: VideoCodecConfiguration) throws -> any VideoCodec {
        let format: VPXVideoCodecSettings.Format
        switch codec {
        case .vp8: format = .vp8
        case .vp9: format = .vp9
        default: throw VideoCodecError.unsupportedCodec
        }
        return try VPXCodec(format: format, operation: operation, configuration: configuration)
    }
}
