import CoreMedia

/// Receives an owned converted sample, potentially from a native callback queue.
/// The receiver must be thread-safe, should return promptly, and may retain the sample.
public typealias VideoCodecOutputHandler = @Sendable (CMSampleBuffer) -> Void
