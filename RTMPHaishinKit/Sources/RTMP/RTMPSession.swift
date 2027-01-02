import Foundation
import HaishinKit

actor RTMPSession: StreamSession, StreamSessionStatisticsProvider, StreamSessionMonitoringDriver {
    var connected: Bool {
        get async {
            await connection.connected
        }
    }

    @AsyncStreamed(.closed)
    private(set) var readyState: AsyncStream<StreamSessionReadyState>

    var stream: any StreamConvertible {
        _stream
    }

    private let uri: RTMPURL
    private let mode: StreamSessionMode
    private var isConnecting = false
    private var retryCount: Int = 0
    private let eventSource = StreamSessionEventSource()

    func observeSessionEvents() async -> AsyncStream<StreamSessionEvent> { eventSource.subscribe() }
    func latestSessionEvent() async -> StreamSessionEvent? { eventSource.latestEvent }

    func driveNetworkMonitor(resetInterval: Bool) async -> NetworkMonitorEvent? {
        await connection.updateStatistics(resetInterval: resetInterval)
    }

    func sampleStatistics(resetInterval: Bool) async -> StreamSessionStatistics? {
        guard _readyState.value == .open, let attempt = eventSource.attemptId,
              var result = await connection.getStatistics(resetInterval: resetInterval) else { return nil }
        result.encoding = await _stream.getEncodingStatistics(resetInterval: resetInterval)
        guard _readyState.value == .open, eventSource.attemptId == attempt else { return nil }
        result.connectionAttemptId = attempt
        return result
    }
    private var maxRetryCount = kStreamSession_maxRetryCount
    private lazy var connection: RTMPConnection = {
        switch mode {
        case .publish:
            return RTMPConnection()
        case .playback:
            return RTMPConnection(flashVer: "MAC 9,0,124,2")
        }
    }()
    private lazy var _stream: RTMPStream = {
        switch mode {
        case .publish:
            return RTMPStream(connection: connection, fcPublishName: uri.streamName)
        case .playback:
            return RTMPStream(connection: connection)
        }
    }()
    private var disconnctedTask: Task<Void, any Error>? {
        didSet {
            oldValue?.cancel()
        }
    }

    init(uri: URL, mode: StreamSessionMode, configuration: (any StreamSessionConfiguration)?) {
        self.uri = RTMPURL(url: uri)
        self.mode = mode
    }

    func setMaxRetryCount(_ maxRetryCount: Int) {
        self.maxRetryCount = maxRetryCount
    }

    func connect(_ disconnected: @Sendable @escaping () -> Void) async throws {
        // Claim the attempt before the first suspension. Only its own retries may replace it.
        guard !isConnecting, _readyState.value != .closing else { return }
        isConnecting = true
        defer { isConnecting = false }
        guard await connection.connected == false else { return }
        _readyState.value = .connecting
        try await connectWithRetry(disconnected)
    }

    private func connectWithRetry(_ disconnected: @Sendable @escaping () -> Void) async throws {
        let attempt = eventSource.begin()
        let source = eventSource
        await connection.setMediaWriteObserver { timestamp in source.mediaWritten(attemptId: attempt, timestamp: timestamp) }
        disconnctedTask = nil
        // Retry handling at the TCP/IP level and during RTMP connection.
        do {
            _ = try await connection.connect(uri.command)
            eventSource.emit("connection_success", attemptId: attempt)
        } catch {
            eventSource.end(reason: "connection_failed", attemptId: attempt)
            guard retryCount < maxRetryCount else {
                retryCount = 0
                _readyState.value = .closed
                throw error
            }
            // It is being delayed using backoff for congestion control.
            do {
                try await Task.sleep(nanoseconds: UInt64(pow(2.0, Double(retryCount))) * 1_000_000_000)
            } catch {
                retryCount = 0
                _readyState.value = .closed
                throw error
            }
            retryCount += 1
            return try await connectWithRetry(disconnected)
        }
        // Buffer a peer close that arrives immediately after the stream start response.
        let statuses = await connection.status
        do {
            retryCount = 0
            switch mode {
            case .publish:
                _ = try await _stream.publish(uri.streamName)
            case .playback:
                _ = try await _stream.play(uri.streamName)
            }
            _readyState.value = .open
            eventSource.emit(mode == .publish ? "publish_started" : "playback_started", attemptId: attempt)
        } catch {
            // Errors at the NetStream layer, such as incorrect stream names,
            // cannot be resolved by retrying, so they are thrown as exceptions.
            // The receive loop may already be closing this connection.
            try? await connection.close()
            if eventSource.attemptId == attempt {
                _readyState.value = .closed
                eventSource.end(reason: "publication_failed", attemptId: attempt)
            }
            throw error
        }
        disconnctedTask = Task {
            for await event in statuses {
                switch event.code {
                case RTMPConnection.Code.connectClosed.rawValue:
                    guard !Task.isCancelled, eventSource.attemptId == attempt else { return }
                    eventSource.end(reason: "transport_closed", attemptId: attempt)
                    _readyState.value = .closed
                    disconnected()
                    return
                default:
                    break
                }
            }
        }
    }

    func close() async throws {
        guard await connection.connected, _readyState.value != .closing else {
            return
        }
        _readyState.value = .closing
        eventSource.requestClose()
        defer {
            // The receive loop may have started tearing down the transport first.
            eventSource.end(reason: "client_closed")
            retryCount = 0
            _readyState.value = .closed
        }
        disconnctedTask = nil
        try await connection.close()
    }
}
