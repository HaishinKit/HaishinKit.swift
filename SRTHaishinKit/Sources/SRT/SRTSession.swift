@preconcurrency import Combine
import Foundation
import HaishinKit

actor SRTSession: StreamSession, StreamSessionStatisticsProvider, StreamSessionMonitoringDriver {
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

    private let uri: URL
    private let mode: StreamSessionMode
    private var retryCount: Int = 0
    private let eventSource = StreamSessionEventSource()

    func observeSessionEvents() -> AsyncStream<StreamSessionEvent> { eventSource.subscribe() }
    func latestSessionEvent() -> StreamSessionEvent? { eventSource.latestEvent }

    func driveNetworkMonitor(resetInterval: Bool) async -> NetworkMonitorEvent? {
        await connection.updateStatistics(resetInterval: resetInterval)
    }

    func sampleStatistics(resetInterval: Bool) async -> StreamSessionStatistics? {
        guard let attempt = eventSource.attemptId, await connection.connected,
              var result = await connection.getStatistics(resetInterval: resetInterval) else { return nil }
        result.encoding = await _stream.getEncodingStatistics(resetInterval: resetInterval)
        guard eventSource.attemptId == attempt, await connection.connected else { return nil }
        result.connectionAttemptId = attempt
        return result
    }
    private var maxRetryCount = kStreamSession_maxRetryCount
    private lazy var connection = SRTConnection()
    private lazy var _stream: SRTStream = {
        SRTStream(connection: connection)
    }()
    private var cancellables: Set<AnyCancellable> = []
    private var disconnctedTask: Task<Void, any Error>? {
        didSet {
            oldValue?.cancel()
        }
    }

    init(uri: URL, mode: StreamSessionMode, configuration: (any StreamSessionConfiguration)?) {
        self.uri = uri
        self.mode = mode
    }

    func setMaxRetryCount(_ maxRetryCount: Int) {
        self.maxRetryCount = maxRetryCount
    }

    func connect(_ disconnected: @Sendable @escaping () -> Void) async throws {
        guard await connection.connected == false else {
            return
        }
        _readyState.value = .connecting
        let attempt = eventSource.begin()
        do {
            try await connection.connect(uri)
            eventSource.emit("connection_success", attemptId: attempt)
        } catch {
            eventSource.end(reason: "connection_failed", attemptId: attempt)
            if let error = error as? SRTConnection.Error {
                switch error {
                case .failedToConnect(let reason):
                    // If the timeout has expired, there is no prospect of successfully reconnecting
                    // even if a retry is attempted, so no retry will be performed.
                    guard reason == .timeout else {
                        retryCount = 0
                        _readyState.value = .closed
                        throw error
                    }
                default:
                    break
                }
            }
            guard retryCount < maxRetryCount else {
                retryCount = 0
                _readyState.value = .closed
                throw error
            }
            // It is being delayed using backoff for congestion control.
            try await Task.sleep(nanoseconds: UInt64(pow(2.0, Double(retryCount))) * 1_000_000_000)
            retryCount += 1
            try await connect(disconnected)
        }
        _readyState.value = .open
        retryCount = 0
        switch mode {
        case .playback:
            await _stream.play()
        case .publish:
            await _stream.publish()
        }
        eventSource.emit(mode == .publish ? "publish_started" : "playback_started", attemptId: attempt)
        disconnctedTask = Task {
            cancellables.removeAll()
            await connection.$connected.sink {
                if $0 == false {
                    self.eventSource.end(reason: "transport_closed", attemptId: attempt)
                    disconnected()
                }
            }.store(in: &cancellables)
        }
    }

    func close() async throws {
        guard await connection.connected else {
            return
        }
        _readyState.value = .closing
        eventSource.requestClose()
        defer { eventSource.end(reason: "client_closed") }
        await connection.close()
        retryCount = 0
        _readyState.value = .closed
    }
}
