import Foundation

/// Register once at application startup, before creating/configuring streams.
/// Factories are Sendable; each lookup constructs a fresh, caller-confined strategy.
public actor VideoCodecRegistry {
    /// Application-wide registry used by the library's normal codec processing paths.
    public static let shared = VideoCodecRegistry()
    private nonisolated let storage = CodecFactoryStorage()
    /// Creates an isolated registry for explicit low-level use; normal streams continue to use `shared`.
    public init() {}

    /// Explicit factory registrations in priority order, excluding the implicit VideoToolbox fallback.
    public var factories: [VideoCodecFactoryInfo] { storage.snapshot.map(\.info) }
    /// Union of registered and built-in formats; this does not advertise transport support or guarantee native setup.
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

    /// Registers a factory for subsequent instance creation without replacing already-created strategies.
    /// For overlapping formats the first registration wins; an explicit factory identifier can override that choice.
    /// - Parameter factory: A Sendable factory with a stable identifier and nonempty capabilities.
    /// - Throws: `VideoCodecError.invalidFactory` for invalid metadata, or
    ///   `VideoCodecError.duplicateFactory` when the identifier is already registered or reserved for the built-in fallback.
    public func register(_ factory: some VideoCodecFactory) throws { try storage.register(factory) }

    /// Creates an independent actor-owned codec handle using the first matching factory or VideoToolbox fallback.
    /// Native implementations may defer allocation until the first input sample.
    /// - Parameters:
    ///   - codec: The compressed bitstream format.
    ///   - operation: Whether the instance encodes images or decodes packets.
    ///   - configuration: Initial common encoder controls; ignored for decoding by built-in factories.
    ///   - factoryIdentifier: An optional exact identifier; nil uses registration priority and then the fallback.
    /// - Returns: A new codec handle with an independent strategy and output sequence.
    /// - Throws: `VideoCodecError.notRegistered` if no factory matches, or a factory-specific setup/configuration error.
    public func make(_ codec: VideoCodecType, operation: VideoCodecOperation,
                     configuration: VideoCodecConfiguration = .init(), factoryIdentifier: String? = nil) async throws -> VideoCodecSession {
        let factory = try resolve(codec, operation: operation, identifier: factoryIdentifier)
        let session = VideoCodecSession(factory: factory, codec: codec, operation: operation, configuration: configuration)
        try await session.prepare()
        return session
    }

    package nonisolated func resolve(_ codec: VideoCodecType, operation: VideoCodecOperation, identifier: String? = nil, preferBuiltin: Bool = false) throws -> any VideoCodecFactory {
        let builtin = VideoToolboxCodecFactory()
        if preferBuiltin, identifier == nil, builtin.capabilities.supports(codec, operation: operation) { return builtin }
        if let entry = storage.snapshot.first(where: {
            (identifier == nil || $0.info.identifier == identifier) && $0.info.capabilities.supports(codec, operation: operation)
        }) { return entry.factory }
        if (identifier == nil || identifier == builtin.identifier), builtin.capabilities.supports(codec, operation: operation) { return builtin }
        throw VideoCodecError.notRegistered
    }
}
