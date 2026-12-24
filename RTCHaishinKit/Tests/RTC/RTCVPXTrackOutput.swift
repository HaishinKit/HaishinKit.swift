import AVFoundation
import HaishinKit
@testable import RTCHaishinKit

final class RTCVPXTrackOutput: RTCTrackDelegate {
    var codecs: [VideoCodecType] = []
    func track(_ track: RTCTrack, readyStateChanged readyState: RTCTrack.ReadyState) {}
    func track(_ track: RTCTrack, didOutput buffer: CMSampleBuffer) {
        if let description = buffer.formatDescription { codecs.append(VideoCodecType(rawValue: description.mediaSubType.rawValue)) }
    }
    func track(_ track: RTCTrack, didOutput buffer: AVAudioCompressedBuffer, when: AVAudioTime) {}
}

