import Foundation

/// A processing failure reported to a stream's registered outputs.
public enum StreamError: Error, Sendable {
    /// A video frame submission failed and HaishinKit discarded the VideoToolbox compression session.
    ///
    /// HaishinKit attempts to create a new session on the next video input.
    /// A failure does not imply a system-wide reset or guarantee successful recovery.
    /// Session creation, decoding and asynchronous output errors are excluded.
    /// - Parameters:
    ///   - operation: The conversion direction. Currently only ``VideoCodecOperation/encode`` is reported.
    ///   - status: The VideoToolbox status, either `kVTVideoEncoderMalfunctionErr` or `kVTInvalidSessionErr`.
    case videoCodec(operation: VideoCodecOperation, status: OSStatus)
}
