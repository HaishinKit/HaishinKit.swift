import CoreMedia
import Foundation

/// Shared encoder controls. Implementation-specific settings remain on standalone codecs.
public struct VideoCodecConfiguration: Codable, Sendable, Equatable {
    public enum BitRateMode: String, Codable, Sendable { case average, constant }
    public var videoSize: CGSize
    public var bitRate: Int
    public var expectedFrameRate: Double
    public var maxKeyFrameIntervalDuration: Int32
    public var scalingMode: VideoCodecSettings.ScalingMode
    public var bitRateMode: BitRateMode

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
