@preconcurrency import AVFoundation
import Foundation
import HaishinKit

final class RTMPAudioPacketTestOutput: StreamOutput, @unchecked Sendable {
    private let lock = NSLock()
    private var packets: [Data] = []
    var snapshot: [Data] {
        lock.lock()
        defer { lock.unlock() }
        return packets
    }
    func stream(_ stream: some StreamConvertible, didOutput buffer: CMSampleBuffer) {}
    func stream(_ stream: some StreamConvertible, didOutput audio: AVAudioBuffer, when: AVAudioTime) {
        guard let pcm = audio as? AVAudioPCMBuffer else { return }
        var bytes = Data()
        for buffer in UnsafeMutableAudioBufferListPointer(pcm.mutableAudioBufferList) {
            if let data = buffer.mData { bytes.append(Data(bytes: data, count: Int(buffer.mDataByteSize))) }
        }
        lock.lock()
        packets.append(bytes)
        lock.unlock()
    }
}
