import CoreMedia
import Foundation

/// Interchangeable video processing strategy. Calls on one instance must be serialized.
/// Native instances stay on their owning stream executor or VideoCodecSession; they need not be Sendable.
public protocol VideoCodec: AnyObject {
    /// Converts input, emitting zero or more owned samples. Asynchronous output is allowed.
    /// Input pixel formats and bit-depth limits are implementation-specific.
    func convert(_ sampleBuffer: CMSampleBuffer, output: AsyncStream<CMSampleBuffer>.Continuation) throws
    /// Updates encoder controls. Unsupported changes must throw without accepting the new configuration.
    func update(_ configuration: VideoCodecConfiguration) throws
    /// Emits pending output before returning. No new input follows a successful finish.
    func finish(output: AsyncStream<CMSampleBuffer>.Continuation) throws
    /// Stops processing and releases native resources. Repeated calls must be safe.
    func invalidate()
}
