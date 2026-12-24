@testable import HaishinKit

struct VideoCodecDecoderTestFactory: VideoCodecFactory {
    let identifier: String
    let codec: VideoCodecType
    let outputs: VideoCodecTestOutputQueue
    var capabilities: VideoCodecCapabilities { .init(decoding: [codec]) }
    func make(_ codec: VideoCodecType, operation: VideoCodecOperation, configuration: VideoCodecConfiguration) throws -> any VideoCodecConvertible {
        guard codec == self.codec, operation == .decode else { throw VideoCodecError.unsupportedCodec }
        return DeferredVideoCodec(outputs: outputs)
    }
}
