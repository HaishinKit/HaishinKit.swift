import CoreMedia
import Foundation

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
