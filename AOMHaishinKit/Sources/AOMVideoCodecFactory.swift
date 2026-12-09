import CoreMedia
import HaishinKit

/// Registers the optional 8-bit AV1 implementation once for the application.
public struct AOMVideoCodecFactory: VideoCodecFactory {
    /// Stable application-wide selection identifier: `aom`.
    public let identifier = "aom"
    /// AV1 Main-profile 8-bit encode/decode support; does not imply transport support.
    public let capabilities = VideoCodecCapabilities(encoding: [.av1], decoding: [.av1])
    private let pixelTransferStrategy: VideoCodecInputConverter.Strategy

    /// Creates a registration factory that uses VideoToolbox where available and vImage on iOS/tvOS 15.
    public init() {
        self.init(pixelTransferStrategy: .automatic)
    }

    /// Creates a registration factory with a specific encoder input conversion strategy.
    /// - Parameter pixelTransferStrategy: Conversion and scaling backend for 8-bit SDR encoding.
    public init(pixelTransferStrategy: VideoCodecInputConverter.Strategy) {
        self.pixelTransferStrategy = pixelTransferStrategy
    }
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
        return try AOMCodec(operation: operation, configuration: configuration, pixelTransferStrategy: pixelTransferStrategy)
    }
}
