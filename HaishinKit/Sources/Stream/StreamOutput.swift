import AVFoundation
import CoreMedia
import Foundation

/// Receives local capture and decoded playback buffers.
public protocol StreamOutput: AnyObject, Sendable {
    /// Receives an audio buffer supplied by capture or playback.
    /// - Parameters:
    ///   - stream: The stream providing the samples.
    ///   - audio: The delivered audio buffer.
    ///   - when: The media time associated with the samples.
    func stream(_ stream: some StreamConvertible, didOutput audio: AVAudioBuffer, when: AVAudioTime)
    /// Receives a video sample supplied by capture or playback.
    ///
    /// Playback is paced for presentation. Without an attached audio player,
    /// video frames older than the last delivered frame are discarded.
    /// - Parameters:
    ///   - stream: The stream providing the sample.
    ///   - video: The delivered video sample buffer.
    func stream(_ stream: some StreamConvertible, didOutput video: CMSampleBuffer)
}
