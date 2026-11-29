import AVFoundation
import CoreVideo
import Foundation
import HaishinKit

final class RTMPVPXTestOutput: StreamOutput, @unchecked Sendable {
    private let lock = NSLock()
    private var frames = 0
    private var lastColors: [String?] = []
    var colors: [String?] { lock.withLock { lastColors } }
    var count: Int { lock.withLock { frames } }
    func stream(_ stream: some StreamConvertible, didOutput buffer: CMSampleBuffer) {
        if let image = buffer.imageBuffer {
            let values = [kCVImageBufferColorPrimariesKey, kCVImageBufferTransferFunctionKey, kCVImageBufferYCbCrMatrixKey].map {
                CVBufferGetAttachment(image, $0, nil)?.takeUnretainedValue() as? String
            }
            lock.withLock { frames += 1; lastColors = values }
        }
    }
    func stream(_ stream: some StreamConvertible, didOutput buffer: AVAudioBuffer, when: AVAudioTime) {}
}
