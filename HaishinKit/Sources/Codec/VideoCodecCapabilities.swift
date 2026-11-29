/// Declared bitstream support, independent of transport negotiation, profiles, and bit depths.
/// Native allocation or processing can still fail for a particular device or configuration.
public struct VideoCodecCapabilities: Sendable, Equatable {
    /// Formats for which the factory can create encoders.
    public let encoding: Set<VideoCodecType>
    /// Formats for which the factory can create decoders.
    public let decoding: Set<VideoCodecType>

    /// Creates capability sets without probing a native codec.
    /// - Parameters:
    ///   - encoding: Encodable formats; defaults to an empty set.
    ///   - decoding: Decodable formats; defaults to an empty set.
    public init(encoding: Set<VideoCodecType> = [], decoding: Set<VideoCodecType> = []) {
        self.encoding = encoding
        self.decoding = decoding
    }

    /// Checks whether the appropriate declared set contains a format.
    /// - Parameters:
    ///   - codec: The bitstream format to check.
    ///   - operation: Whether encoding or decoding is required.
    /// - Returns: `true` when the corresponding set contains the format; no allocation is attempted.
    public func supports(_ codec: VideoCodecType, operation: VideoCodecOperation) -> Bool {
        (operation == .encode ? encoding : decoding).contains(codec)
    }
}
