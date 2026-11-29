import Foundation
import HaishinKit

/// Shares only VPX controls between synchronous peer negotiation and the stream actor.
/// No async work occurs inside the lock. Recursive entry permits a native
/// callback to close its peer while applying a description.
final class RTCVideoSendState: @unchecked Sendable {
    private let lock = NSRecursiveLock()
    private var settings = VideoCodecSettings()
    private var receivers: [UUID: RTCVideoSendLimits] = [:]

    func apply(_ settings: VideoCodecSettings, update: () throws -> Void) throws {
        lock.lock()
        defer { lock.unlock() }
        if !receivers.isEmpty, settings.codec != self.settings.codec {
            throw RTCStream.Error.unsupportedCodec
        }
        for limits in receivers.values { try limits.validate(settings) }
        try update()
        self.settings = settings
    }

    func applyRemote(_ limits: RTCVideoSendLimits, for owner: UUID, update: () throws -> Void) throws {
        lock.lock()
        defer { lock.unlock() }
        try limits.validate(settings)
        let previous = receivers[owner]
        receivers[owner] = limits
        do { try update() }
        catch {
            receivers[owner] = previous
            throw error
        }
    }

    func remove(_ owner: UUID) {
        lock.lock()
        defer { lock.unlock() }
        receivers.removeValue(forKey: owner)
    }
}
