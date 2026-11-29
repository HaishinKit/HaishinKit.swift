import CoreMedia

/// An interchangeable video processing strategy whose calls must be serialized.
/// Native instances remain on the owning stream executor or VideoCodecSession and need not be Sendable.
public protocol VideoCodecConvertible: AnyObject {
    /// Converts input into zero or more owned output samples, possibly asynchronously.
    /// - Parameters:
    ///   - sampleBuffer: Input matching the factory's selected format/direction, pixel limits, and timing requirements.
    ///   - output: The thread-safe output receiver. Native asynchronous callbacks may retain and invoke it.
    /// - Throws: An invalid-input, invalid-state, or native conversion error.
    func convert(_ sampleBuffer: CMSampleBuffer, output: @escaping VideoCodecOutputHandler) throws

    /// Updates encoder controls without accepting unsupported configuration changes.
    /// - Parameter configuration: The complete replacement set of common controls.
    /// - Throws: An invalid-state, unsupported-change, or native update error. Rejected controls must not be adopted.
    func update(_ configuration: VideoCodecConfiguration) throws

    /// Drains pending output before returning successfully; no new input follows successful completion.
    /// - Parameter output: The receiver for any remaining owned samples, called before this method returns.
    /// - Throws: A native drain or invalid-state error. The owner decides whether to retry or invalidate after failure.
    func finish(output: VideoCodecOutputHandler) throws

    /// Cancels processing and releases native resources, potentially discarding pending output.
    /// Repeated calls must be safe. The owner closes its output sequence after cancellation.
    func invalidate()
}
