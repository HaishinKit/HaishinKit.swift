import Foundation

final class CodecFactoryStorage: @unchecked Sendable {
    private let lock = NSLock()
    private var entries: [CodecFactoryEntry] = []
    var snapshot: [CodecFactoryEntry] { lock.withLock { entries } }
    func register(_ factory: some VideoCodecFactory) throws {
        // Do not call user-defined getters while holding the registry lock.
        let info = VideoCodecFactoryInfo(identifier: factory.identifier, capabilities: factory.capabilities)
        guard !info.identifier.isEmpty, !info.capabilities.encoding.isEmpty || !info.capabilities.decoding.isEmpty else { throw VideoCodecError.invalidFactory }
        guard info.identifier != VideoToolboxCodecFactory().identifier else { throw VideoCodecError.duplicateFactory(info.identifier) }
        try lock.withLock {
            guard !entries.contains(where: { $0.info.identifier == info.identifier }) else { throw VideoCodecError.duplicateFactory(info.identifier) }
            entries.append(.init(factory: factory, info: info))
        }
    }
}
