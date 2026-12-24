import CoreMedia
import Foundation
@testable import HaishinKit

struct StubVideoCodecFactory: VideoCodecFactory {
    let identifier: String
    var lifetime = VideoCodecTestLifetime()
    var emitDuringInvalidate = false
    var capabilities: VideoCodecCapabilities { .init(encoding: [.av1], decoding: [.av1]) }
    func make(_ codec: VideoCodecType, operation: VideoCodecOperation, configuration: VideoCodecConfiguration) throws -> any VideoCodecConvertible {
        StubVideoCodec(lifetime, emitDuringInvalidate: emitDuringInvalidate)
    }
}
