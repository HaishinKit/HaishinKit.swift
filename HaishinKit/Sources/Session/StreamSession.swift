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
    func sampleStatistics(resetInterval: Bool) async -> StreamSessionStatistics?
    func observeSessionEvents() async -> AsyncStream<StreamSessionEvent>
    func latestSessionEvent() async -> StreamSessionEvent?
}

extension StreamSessionStatisticsProvider {
    /// A statistics-only custom provider may omit lifecycle recording support.
    public func observeSessionEvents() async -> AsyncStream<StreamSessionEvent> { AsyncStream { $0.finish() } }
    public func latestSessionEvent() async -> StreamSessionEvent? { nil }
}

extension StreamSession {
    /// Takes a fresh snapshot without changing legacy automatic monitoring.
    /// Unsupported custom sessions return nil without adding conformance requirements.
    public func getStatistics(resetInterval: Bool = true) async -> StreamSessionStatistics? {
        await (self as? any StreamSessionStatisticsProvider)?.sampleStatistics(resetInterval: resetInterval)
    }

    /// Each caller receives its own ordered subscription. Subscribe before connecting.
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
    func driveNetworkMonitor(resetInterval: Bool) async -> NetworkMonitorEvent?
}

extension StreamSession {
    /// Explicitly updates RTMP/SRT legacy information and configured bitrate strategies.
    /// No task is scheduled. A peek returns the current event without dispatching it.
    /// Sessions without legacy monitoring return nil (including RTC).
    public func updateStatistics(resetInterval: Bool = true) async -> NetworkMonitorEvent? {
        await (self as? any StreamSessionMonitoringDriver)?.driveNetworkMonitor(resetInterval: resetInterval)
    }
}
