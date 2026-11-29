import Foundation
import VideoToolbox

/// VideoToolbox strategy factory and automatic fallback for the application-wide registry.
/// Its `videotoolbox` identifier is reserved; it need not and cannot be explicitly registered.
public struct VideoToolboxCodecFactory: VideoCodecFactory {
    /// Stable selection identifier for the built-in fallback: `videotoolbox`.
    public let identifier = "videotoolbox"
    /// H.264/HEVC encode/decode formats, plus AV1 decoding when hardware support is reported.
    /// This does not guarantee that a particular profile, configuration, or allocation will succeed.
    public var capabilities: VideoCodecCapabilities {
        var decoding: Set<VideoCodecType> = [.h264, .hevc]
        if VTIsHardwareDecodeSupported(kCMVideoCodecType_AV1) { decoding.insert(.av1) }
        return .init(encoding: [.h264, .hevc], decoding: decoding)
    }
    /// Creates a stateless factory without allocating a VideoToolbox session.
    public init() {}
    /// Creates a VideoToolbox strategy, deferring the native session until its first input.
    /// - Parameters:
    ///   - codec: H.264/HEVC, or AV1 for hardware-supported decoding.
    ///   - operation: The conversion direction. Common encoder profiles are 8-bit SDR.
    ///   - configuration: Common encoder controls; decoder setup derives its format from incoming packets.
    /// - Returns: An independent strategy to confine to one serial executor.
    /// - Throws: `VideoCodecError.unsupportedCodec` for an unsupported pair, or invalid-configuration errors.
    /// Native session creation and conversion can additionally fail when `convert` is called.
    public func make(_ codec: VideoCodecType, operation: VideoCodecOperation,
                     configuration: VideoCodecConfiguration) throws -> any VideoCodecConvertible {
        guard capabilities.supports(codec, operation: operation) else { throw VideoCodecError.unsupportedCodec }
        return try VideoToolboxCodec(codec: codec, operation: operation, configuration: configuration)
    }
}

