import Foundation

/// Register once at application startup, before creating/configuring streams.
/// Factories are Sendable; each lookup constructs a fresh, caller-confined strategy.
public actor VideoCodecRegistry {
    public static let shared = VideoCodecRegistry()
    private nonisolated let storage = CodecFactoryStorage()
    public init() {}

    public var factories: [VideoCodecFactoryInfo] { storage.snapshot.map(\.info) }
    public var capabilities: VideoCodecCapabilities { availableCapabilities }
    package nonisolated var availableCapabilities: VideoCodecCapabilities {
        var encoding = VideoToolboxCodecFactory().capabilities.encoding
        var decoding = VideoToolboxCodecFactory().capabilities.decoding
        for entry in storage.snapshot {
            encoding.formUnion(entry.info.capabilities.encoding)
            decoding.formUnion(entry.info.capabilities.decoding)
        }
        return .init(encoding: encoding, decoding: decoding)
    }

    /// Duplicate identifiers throw. For overlapping codecs the first registration wins;
    /// factoryIdentifier can explicitly select another implementation.
    public func register(_ factory: some VideoCodecFactory) throws { try storage.register(factory) }

    public func make(_ codec: VideoCodecType, operation: VideoCodecOperation,
                     configuration: VideoCodecConfiguration = .init(), factoryIdentifier: String? = nil) async throws -> VideoCodecSession {
        let factory = try resolve(codec, operation: operation, identifier: factoryIdentifier)
        let session = VideoCodecSession(factory: factory, codec: codec, operation: operation, configuration: configuration)
        try await session.prepare()
        return session
    }

    package nonisolated func resolve(_ codec: VideoCodecType, operation: VideoCodecOperation, identifier: String? = nil) throws -> any VideoCodecFactory {
        if let entry = storage.snapshot.first(where: {
            (identifier == nil || $0.info.identifier == identifier) && $0.info.capabilities.supports(codec, operation: operation)
        }) { return entry.factory }
        let builtin = VideoToolboxCodecFactory()
        if (identifier == nil || identifier == builtin.identifier), builtin.capabilities.supports(codec, operation: operation) { return builtin }
        throw VideoCodecError.notRegistered
    }
}
