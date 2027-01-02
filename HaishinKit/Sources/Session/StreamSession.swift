import Foundation

package let kStreamSession_maxRetryCount: Int = 3

/// Represents the type of session to establish.
public enum StreamSessionMode: Sendable {
    /// A publishing session, used to stream media from the local device to a server or peers.
    case publish
    /// A playback session, used to receive and play media streamed from a server or peers.
    case playback
}

/// Represents the current connection state of a session.
public enum StreamSessionReadyState: Int, Sendable {
    /// The session is currently attempting to establish a connection.
    case connecting
    /// The session has been successfully established and is ready for communication.
    case open
    /// The session is in the process of closing the connection.
    case closing
    /// The session has been closed or could not be established.
    case closed
}

/// A type that represents a foundation of streaming session.
///
/// It is designed so that various streaming services can be used through a common API.
/// While coding with the conventional Connection offered flexibility,
/// it also required a certain level of maturity in properly handling network communication.
public protocol StreamSession: NetworkConnection {
    /// The current ready state.
    var readyState: AsyncStream<StreamSessionReadyState> { get }

    /// The stream instance.
    var stream: any StreamConvertible { get async }

    /// Creates a new session with uri.
    init(uri: URL, mode: StreamSessionMode, configuration: (any StreamSessionConfiguration)?)

    /// Sets a max retry count.
    func setMaxRetryCount(_ maxRetryCount: Int)

    /// Creates a connection to the server.
    func connect(_ disconnected: @Sendable @escaping () -> Void) async throws
}

/// Optional capability. The existing StreamSession requirements remain unchanged.
public protocol StreamSessionStatisticsProvider: Actor {
    /// Samples transport and encoding counters for the active attempt.
    /// - Parameter resetInterval: Start a new measurement interval after this read.
    /// - Returns: A fresh snapshot, or nil if unavailable.
    func sampleStatistics(resetInterval: Bool) async -> StreamSessionStatistics?
    /// Subscribes before connection setup to include the first attempt.
    /// - Returns: An independent stream of future events in order. Cancel the consuming task to unsubscribe.
    func observeSessionEvents() async -> AsyncStream<StreamSessionEvent>
    /// Provides a checkpoint for draining subscriptions.
    /// - Returns: The last published event, or nil for sources without checkpoints.
    func latestSessionEvent() async -> StreamSessionEvent?
}

extension StreamSessionStatisticsProvider {
    /// A statistics-only custom provider may omit lifecycle recording support.
    /// - Returns: An empty stream that finishes immediately.
    public func observeSessionEvents() async -> AsyncStream<StreamSessionEvent> { AsyncStream { $0.finish() } }
    /// Defaults to a source without checkpoints.
    /// - Returns: Always nil.
    public func latestSessionEvent() async -> StreamSessionEvent? { nil }
}

extension StreamSession {
    /// Takes a fresh snapshot without driving a legacy bitrate strategy.
    /// Unsupported custom sessions return nil without adding conformance requirements.
    /// SRT shares the native interval across the connection, session and recorder.
    /// - Parameter resetInterval: Start a new measurement interval after this read.
    /// - Returns: A fresh snapshot, or nil if unavailable.
    public func getStatistics(resetInterval: Bool) async -> StreamSessionStatistics? {
        await (self as? any StreamSessionStatisticsProvider)?.sampleStatistics(resetInterval: resetInterval)
    }

    /// Each caller receives its own ordered subscription. Subscribe before connecting.
    /// - Returns: An independent stream of future events in order. Cancel the consuming task to unsubscribe.
    public func events() async -> AsyncStream<StreamSessionEvent> {
        guard let provider = self as? any StreamSessionStatisticsProvider else { return AsyncStream { $0.finish() } }
        return await provider.observeSessionEvents()
    }

    package func recordingCheckpoint() async -> StreamSessionEvent? {
        await (self as? any StreamSessionStatisticsProvider)?.latestSessionEvent()
    }
}

/// Optional legacy strategy driver. Canonical snapshots use getStatistics instead.
public protocol StreamSessionMonitoringDriver: Actor {
    /// Samples the legacy monitor on demand.
    /// - Parameter resetInterval: Advance the legacy interval and dispatch strategy events when true.
    /// - Returns: A monitor event, or nil if no complete interval is available.
    func driveNetworkMonitor(resetInterval: Bool) async -> NetworkMonitorEvent?
}

extension StreamSession {
    /// Explicitly updates RTMP/SRT legacy information and configured bitrate strategies.
    /// No task is scheduled. A peek returns the current event without dispatching it.
    /// Sessions without legacy monitoring return nil (including RTC).
    /// - Parameter resetInterval: Advance the legacy interval and dispatch strategy events when true.
    /// - Returns: A monitor event, or nil if no complete interval is available.
    public func updateStatistics(resetInterval: Bool) async -> NetworkMonitorEvent? {
        await (self as? any StreamSessionMonitoringDriver)?.driveNetworkMonitor(resetInterval: resetInterval)
    }
}
