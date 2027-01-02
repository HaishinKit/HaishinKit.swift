import AVFoundation
import CoreMedia
import Foundation

/// Receives local capture and decoded playback buffers and video encoder failures.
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
    /// Reports a failed video frame submission that discarded the VideoToolbox encoder session.
    ///
    /// Called synchronously on the publishing stream's actor once per failed submission.
    /// Return promptly. HaishinKit attempts to create a session on the next video input.
    /// A failure does not imply a system-wide reset or guarantee successful recovery.
    /// Session creation, decoding and asynchronous output errors are excluded.
    /// The default implementation ignores the event.
    /// - Parameters:
    ///   - stream: The stream whose video encoder failed.
    ///   - status: The VideoToolbox status, either `kVTVideoEncoderMalfunctionErr` or `kVTInvalidSessionErr`.
    func stream(_ stream: some StreamConvertible, didFailToEncodeVideoWithStatus status: OSStatus)
}

extension StreamOutput {
    /// Ignores video encoder failures for outputs that only consume media buffers.
    public func stream(_ stream: some StreamConvertible, didFailToEncodeVideoWithStatus status: OSStatus) {}
}
