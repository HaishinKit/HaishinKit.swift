import Foundation

public struct VideoCodecFactoryInfo: Sendable, Equatable {
    public let identifier: String
    public let capabilities: VideoCodecCapabilities
}
