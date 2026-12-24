import Foundation
import HaishinKit
import VPXHaishinKit

struct RTCVPXTestFactory: VideoCodecFactory {
    let identifier = "rtc-vpx-" + UUID().uuidString
    let capabilities = VPXVideoCodecFactory().capabilities
    func make(_ codec: VideoCodecType, operation: VideoCodecOperation, configuration: VideoCodecConfiguration) throws -> any VideoCodecConvertible {
        try VPXVideoCodecFactory().make(codec, operation: operation, configuration: configuration)
    }
}

