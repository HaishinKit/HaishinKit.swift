import CoreMedia
@testable import HaishinKit

final class DeferredVideoCodec: VideoCodecConvertible {
    private let outputs: VideoCodecTestOutputQueue
    init(outputs: VideoCodecTestOutputQueue) { self.outputs = outputs }
    func convert(_ sampleBuffer: CMSampleBuffer, output: @escaping VideoCodecOutputHandler) throws { outputs.append(output) }
    func update(_ configuration: VideoCodecConfiguration) throws {
        if configuration.bitRate <= 0 { throw VideoCodecError.invalidConfiguration }
    }
    func finish(output: VideoCodecOutputHandler) throws {}
    func invalidate() {}
}
