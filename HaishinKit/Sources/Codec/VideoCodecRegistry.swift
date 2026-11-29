import Foundation

public struct VideoCodecFactoryInfo: Sendable, Equatable {
    public let identifier: String
    public let capabilities: VideoCodecCapabilities
}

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

private final class CodecFactoryStorage: @unchecked Sendable {
    struct Entry: Sendable { let factory: any VideoCodecFactory; let info: VideoCodecFactoryInfo }
    private let lock = NSLock()
    private var entries: [Entry] = []
    var snapshot: [Entry] { lock.withLock { entries } }
    func register(_ factory: some VideoCodecFactory) throws {
        // Do not call user-defined getters while holding the registry lock.
        let info = VideoCodecFactoryInfo(identifier: factory.identifier, capabilities: factory.capabilities)
        guard !info.identifier.isEmpty, !info.capabilities.encoding.isEmpty || !info.capabilities.decoding.isEmpty else { throw VideoCodecError.invalidFactory }
        try lock.withLock {
            guard !entries.contains(where: { $0.info.identifier == info.identifier }) else { throw VideoCodecError.duplicateFactory(info.identifier) }
            entries.append(.init(factory: factory, info: info))
        }
    }
}
