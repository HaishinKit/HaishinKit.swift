import Foundation
import HaishinKit
import libsrt
import Logboard

final actor SRTSocket {
    static let payloadSize: Int = 1316
    static let maxPendingBytes = 64 * 1024 * 1024

    enum Error: Swift.Error {
        case notConnected
        case invalidArgument(_ message: String)
        case rejected(_ reason: SRTRejectReason)
        case illegalState(_ message: String)
    }

    enum Status: Int, CustomDebugStringConvertible {
        case unknown
        case `init`
        case opened
        case listening
        case connecting
        case connected
        case broken
        case closing
        case closed
        case nonexist

        var debugDescription: String {
            switch self {
            case .unknown:
                return "unknown"
            case .`init`:
                return "init"
            case .opened:
                return "opened"
            case .listening:
                return "listening"
            case .connecting:
                return "connecting"
            case .connected:
                return "connected"
            case .broken:
                return "broken"
            case .closing:
                return "closing"
            case .closed:
                return "closed"
            case .nonexist:
                return "nonexist"
            }
        }

        init?(_ status: SRT_SOCKSTATUS) {
            self.init(rawValue: Int(status.rawValue))
            defer {
                logger.trace(debugDescription)
            }
        }
    }

    nonisolated var inputs: AsyncStream<Data> {
        AsyncStream(unfolding: { [weak self] in
            await self?.receive()
        })
    }

    var performanceData: SRTPerformanceData {
        .init(mon: perf)
    }

    var status: Status {
        .init(srt_getsockstate(socket)) ?? .unknown
    }

    private(set) var isRunning = false
    private var perf: CBytePerfMon = .init()
    private var socket: SRTSOCKET = SRT_INVALID_SOCK
    private weak var connection: SRTConnection?
    private var registration: SRTEventLoop.Registration?
    private var outputs: AsyncStream<Data>.Continuation?
    private var sender: Task<Void, Never>?
    private var pendingBytes = 0
    private var sendPayloadSize = SRTSocket.payloadSize
    private var reading = false
    private var sendTimeout = -1
    private var receiveTimeout = -1
    private var connected: Bool {
        status == .connected
    }
    private let windowSizeC: Int32 = 1024 * 4
    private lazy var incomingBuffer: Data = .init(count: Int(windowSizeC))

    init() {
        socket = srt_create_socket()
    }

    init(socket: SRTSOCKET, options: [SRTSocketOption]) async throws {
        self.socket = socket
        try startIO(options)
    }

    deinit {
        if let registration {
            SRTEventLoop.shared.remove(registration)
        }
        sender?.cancel()
        outputs?.finish()
        if socket != SRT_INVALID_SOCK {
            srt_close(socket)
        }
    }

    func attach(_ connection: SRTConnection) -> Bool {
        guard isRunning, connected else { return false }
        self.connection = connection
        return true
    }

    func getSocketOption(_ name: SRTSocketOption.Name) throws -> SRTSocketOption {
        return try SRTSocketOption(name: name, socket: socket)
    }

    func setSocketOption(_ option: SRTSocketOption) throws {
        switch option.name.symbol {
        case SRTO_SNDSYN, SRTO_RCVSYN:
            guard case .bool = option.name.type, !option.boolValue else {
                throw SRTSocketOption.Error.invalidOption("SRT I/O requires nonblocking sockets")
            }
        default:
            break
        }
        try option.setSockflag(socket)
        switch option.name.symbol {
        case SRTO_SNDTIMEO:
            sendTimeout = option.intValue
        case SRTO_RCVTIMEO:
            receiveTimeout = option.intValue
        default:
            break
        }
    }

    func open(_ url: SRTSocketURL) async throws {
        if socket == SRT_INVALID_SOCK {
            throw makeSocketError()
        }
        guard configure(url.options, restriction: .preBind), configure(url.options, restriction: .pre) else {
            throw makeSocketError()
        }
        let status: Int32 = try {
            switch url.mode {
            case .caller:
                guard let remote = url.remote else {
                    throw Error.invalidArgument("missing remote url")
                }
                return try remote.resolve(AI_ADDRCONFIG) { name, length in
                    srt_connect(socket, name, length)
                }
            case .listener:
                guard let local = url.local else {
                    throw Error.invalidArgument("missing local url")
                }
                let _: Int32 = try local.resolve(AI_PASSIVE) { name, length in
                    let status = srt_bind(socket, name, length)
                    if status == SRT_ERROR {
                        return nil
                    } else {
                        return status
                    }
                }
                return srt_listen(socket, 1)
            case .rendezvous:
                guard let remote = url.remote else {
                    throw Error.invalidArgument("missing remote url")
                }
                guard let local = url.local else {
                    throw Error.invalidArgument("missing local url")
                }
                return try remote.resolve(AI_PASSIVE | AI_ADDRCONFIG) { remotename, remotelen in
                    return try local.resolve(AI_PASSIVE | AI_ADDRCONFIG) { localname, locallen in
                        let status = srt_rendezvous(socket, localname, locallen, remotename, remotelen)
                        if status == SRT_ERROR {
                            return nil
                        } else {
                            return status
                        }
                    }
                }
            }
        }()
        guard status != SRT_ERROR else {
            let reason = SRTRejectReason(socket: socket) ?? .unknown
            throw Error.rejected(reason)
        }
        switch url.mode {
        case .listener:
            isRunning = true
        default:
            try startIO(url.options)
        }
    }

    func accept(_ options: [SRTSocketOption]) async throws -> SRTSocket {
        let listeningSocket = socket
        let acceptedSocket: SRTSOCKET
        do {
            acceptedSocket = try await withCheckedThrowingContinuation { continuation in
                // A blocking accept must not occupy Swift's cooperative executor.
                DispatchQueue.global().async {
                    let accepted = srt_accept(listeningSocket, nil, nil)
                    guard accepted != SRT_INVALID_SOCK else {
                        // SRT's last error belongs to the thread that called accept.
                        let message = String(cString: srt_getlasterror_str())
                        continuation.resume(throwing: Error.illegalState(message))
                        return
                    }
                    continuation.resume(returning: accepted)
                }
            }
        } catch {
            stopRunning()
            throw error
        }
        return try await SRTSocket(socket: acceptedSocket, options: options)
    }

    func send(_ data: Data) throws {
        guard isRunning, connected, let outputs else {
            throw Error.notConnected
        }
        guard !data.isEmpty else { return }
        guard sendPayloadSize > 0 else {
            throw Error.invalidArgument("Negotiated MSS cannot fit one MPEG-TS packet")
        }
        guard data.count <= Self.maxPendingBytes - pendingBytes else {
            throw Error.illegalState("SRT send queue limit exceeded")
        }
        pendingBytes += data.count
        outputs.yield(data)
    }

    func stopRunning() {
        guard socket != SRT_INVALID_SOCK else { return }
        isRunning = false
        if let registration {
            SRTEventLoop.shared.remove(registration)
            self.registration = nil
        }
        sender?.cancel()
        sender = nil
        outputs?.finish()
        outputs = nil
        pendingBytes = 0
        srt_close(socket)
        socket = SRT_INVALID_SOCK
    }
}

extension SRTSocket: NetworkTransportReporter {
    // MARK: NetworkTransportReporter
    func makeNetworkTransportReport() -> NetworkTransportReport {
        var bytes = 0
        if isRunning, bstats() != SRT_ERROR {
            // byteSndBuf is averaged. Use the current payload count alongside queued Swift bytes.
            if srt_getsndbuffer(socket, nil, &bytes) == SRT_ERROR {
                bytes = Int(perf.byteSndBuf)
            }
        }
        return .init(
            queueBytesOut: bytes + pendingBytes,
            totalBytesIn: Int(perf.byteRecvTotal),
            totalBytesOut: Int(perf.byteSentTotal)
        )
    }

    func makeNetworkMonitor() -> NetworkMonitor {
        return .init(self)
    }
}

extension SRTSocket {
    private func startIO(_ options: [SRTSocketOption]) throws {
        guard configure(options, restriction: .post) else {
            throw makeSocketError()
        }
        // Configure only established sockets. RCVSYN also changes connect and accept semantics.
        try setSocketOption(.init(name: .sndsyn, value: 0))
        try setSocketOption(.init(name: .rcvsyn, value: 0))
        // EPOLL_OUT promises one free slot. A larger message may still return
        // EASYNCSND indefinitely. Match libsrt's 28-byte IP/UDP and 16-byte SRT
        // header allowance, keeping each message aligned to whole TS packets.
        let capacity = try getSocketOption(.mss).intValue - 28 - 16
        sendPayloadSize = min(Self.payloadSize, capacity / TSPacket.size * TSPacket.size)
        sendTimeout = try getSocketOption(.sndtimeo).intValue
        receiveTimeout = try getSocketOption(.rcvtimeo).intValue
        registration = try SRTEventLoop.shared.register(socket) { [weak self] in
            Task { await self?.failed() }
        }
        let (stream, continuation) = AsyncStream.makeStream(of: Data.self)
        outputs = continuation
        isRunning = true
        sender = Task { [weak self] in
            for await data in stream {
                guard !Task.isCancelled, let self, await self.write(data) else { return }
            }
        }
    }

    private func configure(_ options: [SRTSocketOption], restriction: SRTSocketOption.Restriction) -> Bool {
        var failures: [String] = []
        for option in options where option.name.restriction == restriction {
            do {
                try option.setSockflag(socket)
            } catch {
                failures.append(option.name.rawValue)
            }
        }
        guard failures.isEmpty else {
            logger.error(failures)
            return false
        }
        return true
    }

    private func bstats() -> Int32 {
        guard socket != SRT_INVALID_SOCK else {
            return SRT_ERROR
        }
        return srt_bstats(socket, &perf, 1)
    }

    private func makeSocketError() -> Error {
        let error_message = String(cString: srt_getlasterror_str())
        defer {
            logger.error(error_message)
        }
        if socket != SRT_INVALID_SOCK {
            srt_close(socket)
            socket = SRT_INVALID_SOCK
        }
        return .illegalState(error_message)
    }

    private func write(_ data: Data) async -> Bool {
        guard let registration else { return false }
        var offset = 0
        var deadline: DispatchTime?
        var burst = 0
        while offset < data.count, isRunning, !Task.isCancelled {
            let length = min(sendPayloadSize, data.count - offset)
            let result = data.withUnsafeBytes { bytes in
                guard let pointer = bytes.baseAddress?.advanced(by: offset).assumingMemoryBound(to: CChar.self) else {
                    return SRT_ERROR
                }
                return srt_sendmsg(socket, pointer, Int32(length), -1, 0)
            }
            if result > 0 {
                offset += Int(result)
                pendingBytes -= Int(result)
                deadline = nil
                burst += 1
                if burst == 32 {
                    // Share the actor with close, statistics and the receive side even on a fast link.
                    burst = 0
                    await Task.yield()
                }
                continue
            }
            // Last errors are thread local. Inspect them before yielding to another executor.
            guard result == SRT_ERROR, srt_getlasterror(nil) == SRT_EASYNCSND.rawValue else {
                failed()
                return false
            }
            if deadline == nil, sendTimeout >= 0 {
                deadline = .now() + .milliseconds(sendTimeout)
            }
            guard await SRTEventLoop.shared.wait(.write, on: registration, until: deadline) else {
                failed()
                return false
            }
        }
        return isRunning
    }

    private func receive() async -> Data? {
        guard let registration, !reading else { return nil }
        reading = true
        defer { reading = false }
        let deadline: DispatchTime? = receiveTimeout < 0 ? nil : .now() + .milliseconds(receiveTimeout)
        while isRunning, !Task.isCancelled {
            let result = incomingBuffer.withUnsafeMutableBytes { bytes in
                guard let pointer = bytes.baseAddress?.assumingMemoryBound(to: CChar.self) else {
                    return SRT_ERROR
                }
                return srt_recvmsg(socket, pointer, windowSizeC)
            }
            if result > 0 {
                return incomingBuffer.subdata(in: 0..<Int(result))
            }
            guard result == SRT_ERROR, srt_getlasterror(nil) == SRT_EASYNCRCV.rawValue,
                  await SRTEventLoop.shared.wait(.read, on: registration, until: deadline) else {
                if !Task.isCancelled { failed() }
                return nil
            }
        }
        return nil
    }

    private func failed() {
        guard isRunning else { return }
        stopRunning()
        if let connection {
            Task { await connection.socketDidClose(self) }
        }
    }
}
