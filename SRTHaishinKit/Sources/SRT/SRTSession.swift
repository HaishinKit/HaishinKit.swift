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

    private(set) lazy var connection = SRTConnection()
    private let uri: URL
    private let mode: StreamSessionMode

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
    private lazy var _stream = SRTStream(connection: connection)
    private var transitionTask: Task<Void, any Error>?
    private var statusTask: Task<Void, Never>?

    init(uri: URL, mode: StreamSessionMode, configuration: (any StreamSessionConfiguration)?) {
        self.uri = uri
        self.mode = mode
    }

    deinit {
        statusTask?.cancel()
    }

    func setMaxRetryCount(_ maxRetryCount: Int) {
        self.maxRetryCount = maxRetryCount
    }

    func connect(_ disconnected: @Sendable @escaping () -> Void) async throws {
        guard _readyState.value == .closed else { return }
        _readyState.value = .connecting
        guard !Task.isCancelled else {
            _readyState.value = .closed
            throw CancellationError()
        }
        let start = Task { try await startSession(disconnected) }
        transitionTask = start
        let result = await withTaskCancellationHandler {
            await start.result
        } onCancel: {
            Task { await self.cancelStart(start) }
        }
        // An interrupted start can finish before the socket has been reset for reuse.
        if _readyState.value == .closing {
            _ = await transitionTask?.result
        }
        try result.get()
    }

    func close() async throws {
        switch _readyState.value {
        case .closed:
            return
        case .closing:
            try await transitionTask?.value
            return
        case .connecting, .open:
            break
        }
        eventSource.requestClose()
        _readyState.value = .closing
        statusTask?.cancel()
        statusTask = nil
        let start = transitionTask
        start?.cancel()
        let stop = Task<Void, any Error> {
            // Closing the socket wakes a pending accept. Cancellation stops a retry delay.
            await connection.close()
            _ = await start?.result
            eventSource.end(reason: "client_closed")
            transitionTask = nil
            _readyState.value = .closed
        }
        transitionTask = stop
        try await stop.value
    }

    private func cancelStart(_ start: Task<Void, any Error>) async {
        guard transitionTask == start else { return }
        try? await close()
    }

    private func startSession(_ disconnected: @Sendable @escaping () -> Void) async throws {
        do {
            try await connectWithRetry()
        } catch {
            if _readyState.value == .connecting {
                transitionTask = nil
                _readyState.value = .closed
            }
            throw error
        }

        // Subscribe after setup so the initial .closed cannot signal a disconnect.
        let statuses = await connection.status
        try Task.checkCancellation()
        switch mode {
        case .playback:
            await _stream.play()
        case .publish:
            await _stream.publish()
        }
        // Stream setup can return idle if the peer closes while input is draining.
        let state = await _stream.readyState
        try Task.checkCancellation()
        transitionTask = nil
        _readyState.value = .open
        if state == (mode == .publish ? .publishing : .playing) {
            eventSource.emit(mode == .publish ? "publish_started" : "playback_started")
        }
        statusTask = Task { [weak self] in
            for await status in statuses where status == .closed {
                await self?.didDisconnect(disconnected)
                return
            }
        }
    }

    private func connectWithRetry() async throws {
        var retryCount = 0
        while true {
            try Task.checkCancellation()
            let attempt = eventSource.begin()
            do {
                try await connection.connect(uri)
                eventSource.emit("connection_success", attemptId: attempt)
                return
            } catch {
                eventSource.end(reason: "connection_failed", attemptId: attempt)
                try Task.checkCancellation()
                if case SRTConnection.Error.failedToConnect(let reason) = error, reason != .timeout {
                    throw error
                }
                guard retryCount < maxRetryCount else { throw error }
                try await Task.sleep(nanoseconds: UInt64(pow(2.0, Double(retryCount))) * 1_000_000_000)
                retryCount += 1
            }
        }
    }

    private func didDisconnect(_ disconnected: @Sendable () -> Void) {
        guard !Task.isCancelled, _readyState.value == .open else { return }
        statusTask = nil
        eventSource.end(reason: "transport_closed")
        _readyState.value = .closed
        disconnected()
    }
}
