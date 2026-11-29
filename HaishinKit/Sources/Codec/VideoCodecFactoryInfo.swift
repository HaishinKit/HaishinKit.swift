/// Immutable factory metadata captured when the factory is registered.
public struct VideoCodecFactoryInfo: Sendable, Equatable {
    /// The registered factory's stable selection identifier.
    public let identifier: String
    /// The factory's declared encode/decode formats at registration time.
    public let capabilities: VideoCodecCapabilities
}
