import CoreMedia
import HaishinKit

/// Registers the optional 8-bit AV1 implementation once for the application.
public struct AOMVideoCodecFactory: VideoCodecFactory {
    /// Stable application-wide selection identifier: `aom`.
    public let identifier = "aom"
    /// AV1 Main-profile 8-bit encode/decode support; does not imply transport support.
    public let capabilities = VideoCodecCapabilities(encoding: [.av1], decoding: [.av1])
    /// Creates a stateless registration factory without allocating a native codec.
    public init() {}
    /// Creates an independent AV1 strategy; confine the result to one serial executor.
    /// - Parameters:
    ///   - codec: AV1; other formats are rejected.
    ///   - operation: Encoding of 8-bit SDR images or decoding of matching compressed packets.
    ///   - configuration: Encoder controls, including input conversion dimensions; ignored for decoding.
    /// - Returns: A fresh `VideoCodecConvertible` implementation owning its native resources.
    /// - Throws: `VideoCodecError.unsupportedCodec` for another format, or a configuration/native setup error.
    public func make(_ codec: VideoCodecType, operation: VideoCodecOperation,
                     configuration: VideoCodecConfiguration) throws -> any VideoCodecConvertible {
        guard codec == .av1 else { throw VideoCodecError.unsupportedCodec }
        return try AOMCodec(operation: operation, configuration: configuration)
    }
}
