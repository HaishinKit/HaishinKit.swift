@testable import HaishinKit

struct VideoCodecCounterTestFactory: VideoCodecFactory {
    static let codec = VideoCodecType(rawValue: 0x74637472)
    let identifier: String
    let outputs: VideoCodecTestOutputQueue
    let capabilities = VideoCodecCapabilities(encoding: [codec])
    func make(_ codec: VideoCodecType, operation: VideoCodecOperation, configuration: VideoCodecConfiguration) throws -> any VideoCodecConvertible {
        guard codec == Self.codec, operation == .encode else { throw VideoCodecError.unsupportedCodec }
        return DeferredVideoCodec(outputs: outputs)
    }
}
