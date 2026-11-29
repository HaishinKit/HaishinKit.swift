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

private final class VPXCodec: VideoCodec {
    private let format: VPXVideoCodecSettings.Format
    private let converter: VideoCodecInputConverter?
    private let scalingMode: VideoCodecSettings.ScalingMode
    private let encoder: VPXVideoEncoder?
    private let decoder: VPXVideoDecoder?
    init(format: VPXVideoCodecSettings.Format, operation: VideoCodecOperation, configuration: VideoCodecConfiguration) throws {
        self.format = format
        scalingMode = configuration.scalingMode
        converter = operation == .encode ? try VideoCodecInputConverter(videoSize: configuration.videoSize, scalingMode: configuration.scalingMode) : nil
        encoder = operation == .encode ? try VPXVideoEncoder(settings: configuration.vpxSettings(format)) : nil
        decoder = operation == .decode ? try VPXVideoDecoder(format: format) : nil
    }
    func convert(_ sampleBuffer: CMSampleBuffer, output: AsyncStream<CMSampleBuffer>.Continuation) throws {
        let input = try converter?.convert(sampleBuffer) ?? sampleBuffer
        let samples = try encoder?.encode(input) ?? decoder?.decode(input) ?? []
        for sample in samples { output.yield(sample) }
    }
    func update(_ configuration: VideoCodecConfiguration) throws {
        guard let encoder else { throw VideoCodecError.invalidState }
        guard configuration.scalingMode == scalingMode else { throw VideoCodecError.invalidConfiguration }
        try encoder.update(configuration.vpxSettings(format))
    }
    func finish(output: AsyncStream<CMSampleBuffer>.Continuation) throws {
        for sample in try encoder?.finish() ?? [] { output.yield(sample) }
    }
    func invalidate() { encoder?.invalidate(); decoder?.invalidate() }
}

private extension VideoCodecConfiguration {
    func vpxSettings(_ format: VPXVideoCodecSettings.Format) -> VPXVideoCodecSettings {
        .init(videoSize: videoSize, bitRate: bitRate, expectedFrameRate: expectedFrameRate,
              maxKeyFrameIntervalDuration: Double(maxKeyFrameIntervalDuration), format: format,
              bitRateMode: bitRateMode == .average ? .average : .constant)
    }
}
