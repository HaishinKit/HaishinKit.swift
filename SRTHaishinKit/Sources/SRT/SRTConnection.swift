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
    /// The endpoint URL recorded during connection setup, or `nil` after closing.
    public private(set) var uri: URL?
    /// A Boolean value that indicates whether the SRT connection is established.
    @Published public private(set) var connected = false
    /// The latest socket statistics, or `nil` if no socket exists.
    ///
    /// Reading this property returns the cached snapshot; it does not request a new measurement.
    public var performanceData: SRTPerformanceData? {
        get async {
            return await socket.performanceData
        }
    }

    // The stream retains this single-reader reservation until its read task has stopped.
    final class Playback: Sendable {
        let inputs: AsyncStream<Data>

        fileprivate init(_ socket: SRTSocket) {
            inputs = socket.inputs
        }
    }

    private weak var playback: Playback?
    private var socket: SRTSocket
    private var streams: [SRTStream] = []
    private var connectingSocket: SRTSocket?
    private var closeTask: Task<Void, Never>?
    private var networkMonitor: NetworkMonitor?

    /// Creates a connection and initializes the SRT library.
    public init() {
        srt_startup()
        socket = SRTSocket()
    }

    deinit {
        // Keep the runtime alive until epoll and any suspended I/O have been retired.
        Task { [networkMonitor, streams, socket] in
            await networkMonitor?.stopRunning()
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
        guard connectingSocket == nil, closeTask == nil else { throw Error.invalidState }
        if connected {
            guard option.name.restriction == .post else {
                throw Error.invalidState
            }
            try await socket.setSocketOption(option)
        } else {
            guard option.name.restriction == .pre || option.name.restriction == .preBind else {
                throw Error.invalidState
            }
            try await socket.setSocketOption(option)
        }
    }

    /// Connects to a peer or waits for an incoming connection.
    ///
    /// Specify the mode and socket options as URL query parameters:
    /// - `srt://192.168.1.1:9000?mode=caller` connects to the specified peer.
    /// - `srt://:9000?mode=listener` waits for a peer on the specified port.
    ///
    /// Connected sockets use nonblocking I/O, overriding `sndsyn` and `rcvsyn` in the URL.
    /// A send or receive timeout closes the connection, as does exceeding the 64 MiB
    /// queue limit for unsent payload in Swift.
    ///
    /// - Parameter uri: The SRT endpoint URL.
    /// - Throws: `Error.unsupportedUri` for an invalid URL, `Error.failedToConnect`
    ///   for an SRT rejection, or `Error.invalidState` for other setup failures.
    public func connect(_ uri: URL?) async throws {
        guard let url = SRTSocketURL(uri) else {
            throw Error.unsupportedUri(uri)
        }
        guard connectingSocket == nil, closeTask == nil, self.uri == nil else {
            throw Error.invalidState
        }
        let initial = socket
        // An interrupted accept can return after close has already started a new attempt.
        connectingSocket = initial
        defer {
            if connectingSocket === initial { connectingSocket = nil }
        }
        do {
            try await initial.open(url)
            guard socket === initial, closeTask == nil else { throw Error.invalidState }
            self.uri = uri
            if url.mode == .listener {
                let accepted = try await initial.accept(url.options)
                guard closeTask == nil, socket === initial else {
                    await accepted.stopRunning()
                    throw Error.invalidState
                }
                socket = accepted
                await initial.stopRunning()
            }
            guard connectingSocket === initial, closeTask == nil else { throw Error.invalidState }
            let active = socket
            guard await active.attach(self), socket === active, closeTask == nil else {
                throw Error.invalidState
            }
            let monitor = NetworkMonitor(active)
            let events = await monitor.event
            await monitor.startRunning()
            guard socket === active, closeTask == nil else {
                await monitor.stopRunning()
                throw Error.invalidState
            }
            networkMonitor = monitor
            connected = true
            Task { [weak self] in
                for await event in events {
                    await self?.dispatch(event, from: active)
                }
            }
        } catch {
            if connectingSocket === initial, closeTask == nil {
                self.uri = nil
                let failed = socket
                socket = SRTSocket()
                await failed.stopRunning()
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

    /// Closes the connection and its streams, stops network monitoring, and resets the socket.
    public func close() async {
        if let closeTask {
            await closeTask.value
            return
        }
        guard uri != nil || connectingSocket != nil else { return }
        let task = Task { await finishClosing() }
        closeTask = task
        await task.value
    }

    private func finishClosing() async {
        defer { closeTask = nil }
        connectingSocket = nil
        await networkMonitor?.stopRunning()
        networkMonitor = nil
        for stream in streams {
            await stream.close()
        }
        await socket.stopRunning()
        playback = nil
        uri = nil
        connected = false
        socket = SRTSocket()
    }

    private func dispatch(_ event: NetworkMonitorEvent, from source: SRTSocket) async {
        for stream in streams {
            guard socket === source, closeTask == nil else { return }
            await stream.dispatch(event)
        }
    }

    func socketDidClose(_ source: SRTSocket) async {
        guard socket === source, closeTask == nil else { return }
        await close()
    }

    func send(_ data: Data) async {
        guard connected, closeTask == nil, !Task.isCancelled else { return }
        let active = socket
        do {
            try await active.send(data)
        } catch {
            await socketDidClose(active)
        }
    }

    func prepareStream(_ stream: SRTStream) -> Bool {
        guard connected, closeTask == nil else { return false }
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
}
