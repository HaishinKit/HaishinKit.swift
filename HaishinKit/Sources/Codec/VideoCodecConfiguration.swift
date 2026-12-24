import CoreGraphics
import Foundation

/// Common encoder controls validated when a factory creates or updates a codec.
/// Decoder creation ignores encoder controls. Implementation-specific options remain on standalone codecs.
public struct VideoCodecConfiguration: Codable, Sendable, Equatable {
    /// The encoder's rate-control strategy, rather than a guarantee of actual output throughput.
    public enum BitRateMode: String, Codable, Sendable {
        /// Targets an average bitrate while allowing output size to vary with content.
        case average
        /// Uses constant-rate control targeting the configured bitrate.
        case constant
    }

    /// Output dimensions in pixels. Software factories require positive, even integer dimensions.
    public var videoSize: CGSize
    /// Target compressed video throughput, in bits per second; must be positive.
    public var bitRate: Int
    /// Frame-rate hint, in frames per second, also used when software input has no valid duration.
    /// Built-in factories require a finite value between 0.001 and 1,000,000.
    public var expectedFrameRate: Double
    /// Maximum requested keyframe interval, in whole seconds; built-in factories accept 1...3600.
    public var maxKeyFrameIntervalDuration: Int32
    /// How supported image conversion fits the source into the configured dimensions.
    public var scalingMode: VideoCodecSettings.ScalingMode
    /// The requested rate-control strategy; native support depends on the selected factory and OS.
    public var bitRateMode: BitRateMode

    /// Creates a set of controls without allocating a native codec or validating its limits.
    /// - Parameters:
    ///   - videoSize: Output dimensions; defaults to 640 × 480 pixels.
    ///   - bitRate: Target bits per second; defaults to 1,000,000.
    ///   - expectedFrameRate: Frame-rate hint; defaults to 30 frames per second.
    ///   - maxKeyFrameIntervalDuration: Requested keyframe interval; defaults to 2 seconds.
    ///   - bitRateMode: Average or constant-rate control; defaults to average.
    ///   - scalingMode: Input fitting mode; defaults to trim.
    public init(videoSize: CGSize = .init(width: 640, height: 480), bitRate: Int = 1_000_000,
                expectedFrameRate: Double = 30, maxKeyFrameIntervalDuration: Int32 = 2,
                bitRateMode: BitRateMode = .average, scalingMode: VideoCodecSettings.ScalingMode = .trim) {
        self.scalingMode = scalingMode
        self.videoSize = videoSize
        self.bitRate = bitRate
        self.expectedFrameRate = expectedFrameRate
        self.maxKeyFrameIntervalDuration = maxKeyFrameIntervalDuration
        self.bitRateMode = bitRateMode
    }
}
