import AVFoundation
import Foundation
import HaishinKit

final class RTMPVPXTestOutput: StreamOutput, @unchecked Sendable {
    private let lock = NSLock()
    private var frames = 0
    var count: Int { lock.withLock { frames } }
    func stream(_ stream: some StreamConvertible, didOutput buffer: CMSampleBuffer) {
        if buffer.imageBuffer != nil { lock.withLock { frames += 1 } }
    }
    func stream(_ stream: some StreamConvertible, didOutput buffer: AVAudioBuffer, when: AVAudioTime) {}
}
