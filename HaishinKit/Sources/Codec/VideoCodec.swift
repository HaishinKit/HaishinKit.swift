import CoreMedia
import Foundation

/// A video bitstream identifier, independent of a codec implementation.
public struct VideoCodecType: RawRepresentable, Hashable, Codable, Sendable {
    public let rawValue: CMVideoCodecType
    public init(rawValue: CMVideoCodecType) { self.rawValue = rawValue }
    public static let h264 = Self(rawValue: kCMVideoCodecType_H264)
    public static let hevc = Self(rawValue: kCMVideoCodecType_HEVC)
    public static let av1 = Self(rawValue: kCMVideoCodecType_AV1)
    public static let vp8 = Self(rawValue: 0x76703038)
    public static let vp9 = Self(rawValue: kCMVideoCodecType_VP9)
}

public enum VideoCodecOperation: String, Codable, Sendable { case encode, decode }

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

public struct VideoCodecCapabilities: Sendable, Equatable {
    public let encoding: Set<VideoCodecType>
    public let decoding: Set<VideoCodecType>
    public init(encoding: Set<VideoCodecType> = [], decoding: Set<VideoCodecType> = []) {
        self.encoding = encoding
        self.decoding = decoding
    }
    public func supports(_ codec: VideoCodecType, operation: VideoCodecOperation) -> Bool {
        (operation == .encode ? encoding : decoding).contains(codec)
    }
}

/// A factory creates fresh strategies, never shared mutable native codec instances.
public protocol VideoCodecFactory: Sendable {
    var identifier: String { get }
    var capabilities: VideoCodecCapabilities { get }
    func make(_ codec: VideoCodecType, operation: VideoCodecOperation,
              configuration: VideoCodecConfiguration) throws -> any VideoCodec
}

public enum VideoCodecError: Swift.Error, Equatable {
    case invalidFactory
    case duplicateFactory(String)
    case notRegistered
    case unsupportedCodec
    case invalidConfiguration
    case invalidInput
    case invalidState
}
