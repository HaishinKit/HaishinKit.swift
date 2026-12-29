import AVFoundation

/// Buffers received from the mixer or a codec are owned and remain read-only
/// until delivery. Audio and video use a single submission order per queue.
package enum StreamSample: Sendable {
    case video(CMSampleBuffer)
    case audio(AVAudioBuffer, AVAudioTime)

    package var isImage: Bool {
        if case .video(let sample) = self { return sample.imageBuffer != nil }
        return false
    }
}
