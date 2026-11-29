import Foundation
import VideoToolbox

/// Opt-in VideoToolbox strategy for session-owned codec registries.
public struct VideoToolboxCodecFactory: VideoCodecFactory {
    public let identifier = "videotoolbox"
    public var capabilities: VideoCodecCapabilities {
        var decoding: Set<VideoCodecType> = [.h264, .hevc]
        if VTIsHardwareDecodeSupported(kCMVideoCodecType_AV1) { decoding.insert(.av1) }
        return .init(encoding: [.h264, .hevc], decoding: decoding)
    }
    public init() {}
    public func make(_ codec: VideoCodecType, operation: VideoCodecOperation,
                     configuration: VideoCodecConfiguration) throws -> any VideoCodec {
        guard capabilities.supports(codec, operation: operation) else { throw VideoCodecError.unsupportedCodec }
        return try VideoToolboxCodec(codec: codec, operation: operation, configuration: configuration)
    }
}

