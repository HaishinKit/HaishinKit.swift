import Combine
import Foundation
import HaishinKit
import libsrt

/// Manages an SRT connection for publishing or receiving media.
///
/// Each instance supports one peer connection at a time.
public actor SRTConnection: NetworkConnection {
    /// Errors that can occur when connecting or configuring an SRT connection.
    public enum Error: Swift.Error {
        /// The operation is invalid in the current state, or connection setup failed without a rejection reason.
        case invalidState
        /// The endpoint URL is missing or does not use the `srt` scheme.
        case unsupportedUri(_ uri: URL?)
        /// Connection setup failed with the associated SRT rejection reason.
        case failedToConnect(_ reason: SRTRejectReason)
    }

    /// The version of the underlying SRT library.
    public static let version: String = SRT_VERSION_STRING
    /// The requested endpoint, set before opening the socket and cleared on failure or close.
    ///
    /// A non-`nil` value includes connections still being established. Wait for
    /// ``SRTSocketStatus/listening`` on ``status`` before advertising a listener's port.
    public private(set) var uri: URL?
    /// A Boolean value that indicates whether the SRT connection is established.
    ///
    /// After successful setup this stays `true` until shutdown completes.
    /// Observe ``status`` to detect a failure or the start of shutdown.
    @Published public private(set) var connected = false
    /// The current connection state followed by distinct state changes in order.
    ///
    /// Each read creates an independent subscription. Read this property before
    /// calling ``connect(_:)`` to receive every transition, including a brief
    /// `.listening` state. Cancel the consuming task to end its subscription.
    /// Subscriptions survive ``close()`` and reconnection and finish when this
    /// connection is deallocated.
    ///
    /// A connection starts `.closed` and enters `.connecting` during setup. A listener
    /// reports `.listening` while waiting for a peer. Setup ends in `.connected` or,
    /// on failure, `.closed`. An I/O failure reports `.broken` before shutdown.
    /// Shutdown reports `.closing` and then `.closed`.
    public var status: AsyncStream<SRTSocketStatus> {
        let id = UUID()
        let (stream, continuation) = AsyncStream<SRTSocketStatus>.makeStream()
        continuation.onTermination = { [weak self] _ in
            Task { await self?.removeSubscription(id) }
        }
        subscriptions[id] = continuation
        continuation.yield(currentStatus)
        return stream
    }
    /// Reads fresh native statistics for the connected peer.
    ///
    /// The interval is shared by all readers of this connection, including session statistics
    /// and the optional recorder. Coordinate one resetting reader per connection.
    /// - Parameter resetInterval: When true, start a new interval after sampling. Totals are preserved.
    /// - Returns: The snapshot, or nil when no peer is connected or the connection changed.
    /// - Throws: A socket error if libsrt cannot read statistics for a connected peer.
    public func getPerformanceData(resetInterval: Bool) async throws -> SRTPerformanceData? {
        guard currentStatus == .connected else { return nil }
        let active = socket
        let snapshot = try await active.getPerformanceData(resetInterval: resetInterval)
        guard isCurrent(active), currentStatus == .connected else { return nil }
        return snapshot
    }

    /// Samples the same native interval as ``getPerformanceData(resetInterval:)`` in common units.
    /// - Parameter resetInterval: When true, reset the native interval after sampling.
    /// - Returns: SRT transport statistics in bits per second and milliseconds, or nil if unavailable.
    public func getStatistics(resetInterval: Bool) async -> StreamSessionStatistics? {
        guard let data = try? await getPerformanceData(resetInterval: resetInterval) else { return nil }
        var result = StreamSessionStatistics(
            timestampNanos: streamMonotonicTime(),
            totalBytesSent: Int64(clamping: data.bytesSent),
            totalBytesReceived: Int64(clamping: data.bytesReceived),
            sendBitrate: data.sendRateMbps * 1_000_000,
            receiveBitrate: data.receiveRateMbps * 1_000_000,
            queuedSendBytes: Int64(data.sendBufferBytes),
            transportLayer: "srt_transport"
        )
        result.roundTripTimeMillis = data.roundTripTimeMs
        let bandwidth = data.mbpsBandwidth * 1_000_000
        result.estimatedAvailableBitrate = bandwidth >= 1 && bandwidth < Double(Int64.max) ? Int64(bandwidth) : nil
        result.totalPacketsSent = data.pktSentTotal
        result.totalPacketsReceived = data.pktRecvTotal
        result.totalPacketsLostOnSend = Int64(data.pktSndLossTotal)
        result.totalPacketsLostOnReceive = Int64(data.pktRcvLossTotal)
        result.totalPacketsRetransmitted = Int64(data.pktRetransTotal)
        result.sendBufferDurationMillis = Double(data.msSndBuf)
        return result
    }

    /// Samples the bitrate strategy without resetting the native SRT measurement interval.
    /// - Parameter resetInterval: Advance the strategy interval and dispatch the event when true.
    /// - Returns: The monitor event, or nil if disconnected or no interval is available.
    public func updateStatistics(resetInterval: Bool) async -> NetworkMonitorEvent? {
        guard currentStatus == .connected, let monitor = networkMonitor else { return nil }
        let active = socket
        guard let event = try? await monitor.collect(resetInterval: resetInterval),
              isCurrent(active) else { return nil }
        if resetInterval { await dispatch(event, from: active) }
        return event
    }

    private weak var playback: Playback?
    private var socket: SRTSocket
    private var streams: [SRTStream] = []
    private var closeTask: Task<Void, Never>?
    private var networkMonitor: NetworkMonitor?
    private var subscriptions: [UUID: AsyncStream<SRTSocketStatus>.Continuation] = [:]
    private var currentStatus: SRTSocketStatus = .closed {
        didSet {
            guard currentStatus != oldValue else { return }
            if currentStatus == .connected {
                connected = true
            } else if currentStatus == .closed, connected {
                connected = false
            }
            for continuation in subscriptions.values {
                continuation.yield(currentStatus)
            }
        }
    }

    /// Creates a connection and initializes the SRT library.
    public init() {
        srt_startup()
        socket = SRTSocket()
    }

    deinit {
        for continuation in subscriptions.values {
            continuation.finish()
        }
        // Keep the runtime alive until epoll and any suspended I/O have been retired.
        Task { [streams, socket] in
            for stream in streams {
                await stream.close()
            }
            await socket.stopRunning()
            // The final cleanup joins libsrt's garbage collector.
            DispatchQueue.global().async { srt_cleanup() }
        }
    }

    /// Reads an option from the current socket.
    ///
    /// - Parameter name: The option to read.
    /// - Returns: The option value, or `nil` if no socket exists.
    /// - Throws: `SRTSocketOption.Error.invalidOption` if the library cannot read the option.
    public func getSocketOption(_ name: SRTSocketOption.Name) async throws -> SRTSocketOption? {
        try await socket.getSocketOption(name)
    }

    /// Applies an option to the current socket.
    ///
    /// Before connecting, this method accepts `.preBind` and `.pre` options. After connecting,
    /// it accepts only `.post` options. Synchronous sending and receiving cannot be enabled.
    /// Changes to `.sndtimeo` or `.rcvtimeo` apply to subsequent waits.
    ///
    /// - Parameter option: The option and value to apply.
    /// - Throws: `Error.invalidState` if the option is not allowed in the current state,
    ///   or `SRTSocketOption.Error.invalidOption` if the option enables synchronous I/O or the library rejects it.
    public func setSocketOption(_ option: SRTSocketOption) async throws {
        switch (currentStatus, option.name.restriction) {
        case (.closed, .pre), (.closed, .preBind), (.connected, .post):
            try await socket.setSocketOption(option)
        default:
            throw Error.invalidState
        }
    }

    /// Connects to a peer or waits for an incoming connection.
    ///
    /// Specify the mode and socket options as URL query parameters:
    /// - `srt://192.168.1.1:9000?mode=caller` connects to the specified peer.
    /// - `srt://:9000?mode=listener` waits for a peer on the specified port.
    ///
    /// Connected sockets use nonblocking I/O, overriding `sndsyn` and `rcvsyn` in the URL.
    /// A send or receive timeout closes the connection, as does a write that would
    /// exceed the 64 MiB limit of the Swift socket send queue.
    /// Call ``close()`` to interrupt a listener that is already waiting for a peer.
    ///
    /// - Parameter uri: The SRT endpoint URL.
    /// - Throws: `Error.unsupportedUri` for an invalid URL, `Error.failedToConnect`
    ///   for an SRT rejection, `CancellationError` if the task was already cancelled
    ///   on entry, or `Error.invalidState` for other setup failures.
    public func connect(_ uri: URL?) async throws {
        try Task.checkCancellation()
        guard let url = SRTSocketURL(uri) else {
            throw Error.unsupportedUri(uri)
        }
        guard currentStatus == .closed else {
            throw Error.invalidState
        }
        self.uri = url.url
        currentStatus = .connecting
        // A suspended attempt can resume after close() has replaced the socket.
        var active = socket
        do {
            try await active.open(url)
            guard isCurrent(active) else { throw Error.invalidState }
            if url.mode == .listener {
                currentStatus = .listening
                let listener = active
                let accepted = try await listener.accept(url.options)
                guard isCurrent(listener) else {
                    await accepted.stopRunning()
                    throw Error.invalidState
                }
                active = accepted
                socket = accepted
                await listener.stopRunning()
                guard isCurrent(active) else { throw Error.invalidState }
            }
            guard await active.attach(self), isCurrent(active) else {
                throw Error.invalidState
            }
            networkMonitor = NetworkMonitor(active)
            currentStatus = .connected
        } catch {
            await active.stopRunning()
            if isCurrent(active) {
                self.uri = nil
                socket = SRTSocket()
                currentStatus = .closed
            }
            guard let error = error as? SRTSocket.Error else {
                throw Error.invalidState
            }
            switch error {
            case .rejected(let reason):
                throw Error.failedToConnect(reason)
            default:
                throw Error.invalidState
            }
        }
    }

    /// Closes the connection and its streams, discards the monitoring baseline, and resets the socket.
    public func close() async {
        if let closeTask {
            await closeTask.value
            return
        }
        guard currentStatus != .closed else { return }
        let task = Task { await finishClosing() }
        closeTask = task
        currentStatus = .closing
        await task.value
    }

    func socketDidClose(_ source: SRTSocket) async {
        guard isCurrent(source) else { return }
        currentStatus = .broken
        await close()
    }

    func send(_ data: Data) async {
        guard currentStatus == .connected, !Task.isCancelled else { return }
        let active = socket
        do {
            try await active.send(data)
        } catch {
            await socketDidClose(active)
        }
    }

    func prepareStream(_ stream: SRTStream) -> Bool {
        guard currentStatus == .connected else { return false }
        // Registration in SRTStream.init may still be queued when playback or publishing starts.
        addStream(stream)
        return true
    }

    func beginPlayback(for stream: SRTStream) -> Playback? {
        guard playback == nil, prepareStream(stream) else { return nil }
        let reader = Playback(socket)
        playback = reader
        return reader
    }

    func addStream(_ stream: SRTStream) {
        guard !streams.contains(where: { $0 === stream }) else {
            return
        }
        streams.append(stream)
    }

    func removeStream(_ stream: SRTStream) {
        if let index = streams.firstIndex(where: { $0 === stream }) {
            streams.remove(at: index)
        }
    }

    private func removeSubscription(_ id: UUID) {
        subscriptions[id] = nil
    }

    private func isCurrent(_ source: SRTSocket) -> Bool {
        socket === source && closeTask == nil
    }

    private func finishClosing() async {
        defer { closeTask = nil }
        networkMonitor = nil
        for stream in streams {
            await stream.close()
        }
        await socket.stopRunning()
        playback = nil
        uri = nil
        socket = SRTSocket()
        currentStatus = .closed
    }

    private func dispatch(_ event: NetworkMonitorEvent, from source: SRTSocket) async {
        for stream in streams {
            guard isCurrent(source) else { return }
            await stream.dispatch(event)
        }
    }
}
