import AVFoundation
import CoreMedia
import Foundation

/// Receives local capture buffers, decoded playback buffers, and stream errors.
public protocol StreamOutput: AnyObject, Sendable {
    /// Receives an audio buffer supplied by capture or playback.
    /// - Parameters:
    ///   - stream: The stream providing the samples.
    ///   - audio: The delivered audio buffer.
    ///   - when: The media time associated with the samples.
    func stream(_ stream: some StreamConvertible, didOutput audio: AVAudioBuffer, when: AVAudioTime)
    /// Receives a video sample supplied by capture or playback.
    ///
    /// Playback is paced for presentation.
    /// - Parameters:
    ///   - stream: The stream providing the sample.
    ///   - video: The delivered video sample buffer.
    func stream(_ stream: some StreamConvertible, didOutput video: CMSampleBuffer)

    /// Reports a stream processing failure.
    ///
    /// Called synchronously on the publishing stream's actor once per failed video
    /// submission that triggers encoder recovery. Return promptly to avoid delaying
    /// the next frame. The default implementation ignores the event.
    /// - Parameters:
    ///   - stream: The stream that encountered the failure.
    ///   - error: The failure and its underlying status.
    func stream(_ stream: some StreamConvertible, didFailWithError error: StreamError)
}

extension StreamOutput {
    /// Ignores stream errors for outputs that only consume media buffers.
    public func stream(_ stream: some StreamConvertible, didFailWithError error: StreamError) {}
}
