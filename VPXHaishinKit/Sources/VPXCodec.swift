import CoreMedia
import HaishinKit

final class VPXCodec: VideoCodecConvertible {
    private let format: VPXVideoCodecSettings.Format
    private let converter: VideoCodecInputConverter?
    private let scalingMode: VideoCodecSettings.ScalingMode
    private let encoder: VPXVideoEncoder?
    private let decoder: VPXVideoDecoder?
    init(format: VPXVideoCodecSettings.Format, operation: VideoCodecOperation, configuration: VideoCodecConfiguration,
         pixelTransferStrategy: VideoCodecInputConverter.Strategy) throws {
        self.format = format
        scalingMode = configuration.scalingMode
        converter = operation == .encode ? try VideoCodecInputConverter(
            videoSize: configuration.videoSize, scalingMode: configuration.scalingMode, strategy: pixelTransferStrategy
        ) : nil
        encoder = operation == .encode ? try VPXVideoEncoder(settings: configuration.vpxSettings(format)) : nil
        decoder = operation == .decode ? try VPXVideoDecoder(format: format) : nil
    }
    func convert(_ sampleBuffer: CMSampleBuffer, output: @escaping VideoCodecOutputHandler) throws {
        let input = try converter?.convert(sampleBuffer) ?? sampleBuffer
        let samples = try encoder?.encode(input) ?? decoder?.decode(input) ?? []
        for sample in samples { output(sample) }
    }
    func update(_ configuration: VideoCodecConfiguration) throws {
        guard let encoder else { throw VideoCodecError.invalidState }
        guard configuration.scalingMode == scalingMode else { throw VideoCodecError.invalidConfiguration }
        try encoder.update(configuration.vpxSettings(format))
    }
    func finish(output: VideoCodecOutputHandler) throws {
        for sample in try encoder?.finish() ?? [] { output(sample) }
    }
    func invalidate() { encoder?.invalidate(); decoder?.invalidate() }
}
