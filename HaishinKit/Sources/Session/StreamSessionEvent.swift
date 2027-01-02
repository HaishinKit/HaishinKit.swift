import Foundation

/// A protocol observation. Identifiers/reasons never contain URLs, stream keys, or raw errors.
public struct StreamSessionEvent: Sendable, Equatable {
    /// Lifecycle event name, such as connection_attempt or session_closed.
    public let name: String
    /// Monotonic uptime in nanoseconds when observed.
    public let timestampNanos: Int64
    /// UUID string identifying one connection attempt.
    public let attemptId: String
    /// Optional reason code free of endpoint and credential information.
    public let reason: String?
    /// Monotonically increasing per event source; 0 means no drain-checkpoint support.
    public let sequence: Int64

    /// Creates an event. Use the same attempt identifier through closure.
    /// - Parameters:
    ///   - name: Lifecycle event name, such as connection_attempt or session_closed.
    ///   - attemptId: UUID string identifying one connection attempt.
    ///   - timestampNanos: Monotonic uptime in nanoseconds when observed.
    ///   - reason: Optional reason code free of endpoint and credential information.
    ///   - sequence: Source sequence number, or zero to disable checkpoint draining.
    public init(name: String, attemptId: String, timestampNanos: Int64 = Int64(clamping: DispatchTime.now().uptimeNanoseconds), reason: String? = nil, sequence: Int64 = 0) {
        self.name = name
        self.attemptId = attemptId
        self.timestampNanos = timestampNanos
        self.reason = reason
        self.sequence = sequence
    }
}

/// Ordered multicast, independent of the existing single-consumer readyState streams.
package final class StreamSessionEventSource: @unchecked Sendable {
    private let lock = NSLock()
    private var subscribers: [UUID: AsyncStream<StreamSessionEvent>.Continuation] = [:]
    private var attempt: String?
    private var latest: StreamSessionEvent?
    private var closingByClient = false
    private var observedMediaWrite = false
    private var sequence: Int64 = 0

    package init() {}
    package var attemptId: String? { lock.withLock { attempt } }
    package var latestEvent: StreamSessionEvent? { lock.withLock { latest } }

    package func subscribe() -> AsyncStream<StreamSessionEvent> {
        let id = UUID()
        return AsyncStream { continuation in
            lock.withLock { subscribers[id] = continuation }
            continuation.onTermination = { [weak self] _ in
                self?.lock.withLock { _ = self?.subscribers.removeValue(forKey: id) }
            }
        }
    }

    @discardableResult package func begin() -> String {
        lock.withLock {
            let id = UUID().uuidString.lowercased()
            attempt = id
            closingByClient = false
            observedMediaWrite = false
            yield("connection_attempt", attempt: id)
            return id
        }
    }

    package func emit(_ name: String, reason: String? = nil, timestamp: Int64 = streamMonotonicTime(), attemptId: String? = nil) {
        lock.withLock {
            guard let attempt else { return }
            if let attemptId, attemptId != attempt { return }
            yield(name, attempt: attempt, reason: reason, timestamp: timestamp)
        }
    }

    package func end(reason: String, timestamp: Int64 = streamMonotonicTime(), attemptId: String? = nil) {
        lock.withLock {
            guard let attempt else { return }
            if let attemptId, attemptId != attempt { return }
            yield("session_closed", attempt: attempt, reason: closingByClient ? "client_closed" : reason, timestamp: timestamp)
            self.attempt = nil
        }
    }

    package func requestClose() {
        lock.withLock {
            closingByClient = true
            // During retry backoff the failed attempt has already emitted session_closed.
            if attempt == nil, let latest, latest.name == "session_closed", latest.reason != "client_closed" {
                yield("broadcast_ended", attempt: latest.attemptId, reason: "client_closed")
            }
        }
    }

    package func mediaWritten(attemptId: String, timestamp: Int64) {
        lock.withLock {
            guard attempt == attemptId, !observedMediaWrite else { return }
            observedMediaWrite = true
            yield("media_written", attempt: attemptId, timestamp: timestamp)
        }
    }

    private func yield(_ name: String, attempt: String, reason: String? = nil, timestamp: Int64 = streamMonotonicTime()) {
        sequence += 1
        let event = StreamSessionEvent(name: name, attemptId: attempt, timestampNanos: timestamp, reason: reason, sequence: sequence)
        latest = event
        for continuation in subscribers.values { continuation.yield(event) }
    }
}
