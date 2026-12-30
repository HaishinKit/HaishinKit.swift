import AVFoundation

/// A receiver and its queue belong to one codec run. A retained delegate
/// from an earlier run cannot submit packets to the new consumer.
final class CodecDelivery: AudioCodecDelegate, VideoCodecDelegate {
    let queue = MediaQueue<StreamSample>()

    func audioCodec(didOutput buffer: AVAudioBuffer, when: AVAudioTime) {
        queue.append(.audio(buffer, when))
    }

    func videoCodec(didOutput sampleBuffer: CMSampleBuffer) {
        queue.append(.video(sampleBuffer))
    }
}
