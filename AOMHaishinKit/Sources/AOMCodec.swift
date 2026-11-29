import CoreMedia
import HaishinKit

final class AOMCodec: VideoCodec {
    private let converter: VideoCodecInputConverter?
    private let scalingMode: VideoCodecSettings.ScalingMode
    private let encoder: AOMVideoEncoder?
    private let decoder: AOMVideoDecoder?
    init(operation: VideoCodecOperation, configuration: VideoCodecConfiguration) throws {
        scalingMode = configuration.scalingMode
        converter = operation == .encode ? try VideoCodecInputConverter(videoSize: configuration.videoSize, scalingMode: configuration.scalingMode) : nil
        encoder = operation == .encode ? try AOMVideoEncoder(settings: configuration.aomSettings) : nil
        decoder = operation == .decode ? try AOMVideoDecoder() : nil
    }
    func convert(_ sampleBuffer: CMSampleBuffer, output: AsyncStream<CMSampleBuffer>.Continuation) throws {
        let input = try converter?.convert(sampleBuffer) ?? sampleBuffer
        let samples = try encoder?.encode(input) ?? decoder?.decode(input) ?? []
        for sample in samples { output.yield(sample) }
    }
    func update(_ configuration: VideoCodecConfiguration) throws {
        guard let encoder else { throw VideoCodecError.invalidState }
        guard configuration.scalingMode == scalingMode else { throw VideoCodecError.invalidConfiguration }
        try encoder.update(configuration.aomSettings)
    }
    func finish(output: AsyncStream<CMSampleBuffer>.Continuation) throws {
        for sample in try encoder?.finish() ?? [] { output.yield(sample) }
    }
    func invalidate() { encoder?.invalidate(); decoder?.invalidate() }
}
