import CoreMedia
import HaishinKit

/// Registers optional 8-bit VP8 and VP9 strategies once for the application.
public struct VPXVideoCodecFactory: VideoCodecFactory {
    /// Stable application-wide selection identifier: `vpx`.
    public let identifier = "vpx"
    /// 8-bit VP8 and VP9 profile-0 encode/decode support; does not imply transport support.
    public let capabilities = VideoCodecCapabilities(encoding: [.vp8, .vp9], decoding: [.vp8, .vp9])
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
        return try VPXCodec(format: format, operation: operation, configuration: configuration, pixelTransferStrategy: pixelTransferStrategy)
    }
}
