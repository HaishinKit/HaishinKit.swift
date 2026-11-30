@preconcurrency import AVFoundation
import Foundation
import HaishinKit

final class RTMPPresentationTestOutput: StreamOutput, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [CMTime] = []
    var times: [CMTime] { lock.withLock { values } }
    func stream(_ stream: some StreamConvertible, didOutput sample: CMSampleBuffer) {
        lock.withLock { values.append(sample.presentationTimeStamp) }
    }
    func stream(_ stream: some StreamConvertible, didOutput audio: AVAudioBuffer, when: AVAudioTime) {}
}
