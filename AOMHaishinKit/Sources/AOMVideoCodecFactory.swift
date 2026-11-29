import CoreMedia
import HaishinKit

/// Registers the optional 8-bit AV1 implementation once for the application.
public struct AOMVideoCodecFactory: VideoCodecFactory {
    public let identifier = "aom"
    public let capabilities = VideoCodecCapabilities(encoding: [.av1], decoding: [.av1])
    public init() {}
    public func make(_ codec: VideoCodecType, operation: VideoCodecOperation,
                     configuration: VideoCodecConfiguration) throws -> any VideoCodec {
        guard codec == .av1 else { throw VideoCodecError.unsupportedCodec }
        return try AOMCodec(operation: operation, configuration: configuration)
    }
}
