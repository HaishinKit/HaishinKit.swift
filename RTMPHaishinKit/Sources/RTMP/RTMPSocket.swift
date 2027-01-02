import Foundation
import HaishinKit
import Network

final actor RTMPSocket {
    static let defaultWindowSizeC = Int(UInt8.max)
    typealias ReceivedData = (data: Data, receivedAt: DispatchTime)

    enum Error: Swift.Error {
        case invalidState
        case endOfStream
        case connectionTimedOut
        case connectionNotEstablished(_ error: NWError?)
    }

    private(set) var pathReport: NWConnection.DataTransferReport.PathReport?
    private var timeout: UInt64 = 15
    private var connected = false
    private var windowSizeC = RTMPSocket.defaultWindowSizeC
    private var securityLevel: StreamSocketSecurityLevel = .none
    private var totalBytesIn = 0
    private var queueBytesOut = 0
    private let outputBuffer = RTMPChunkBuffer()
    private struct Write: Sendable {
        let chunks: [Data]
        let firstChunkCompleted: (@Sendable (Int64) -> Void)?
    }
    private let output = MediaQueue<Write>()
    private var totalBytesOut = 0
    private var parameters: NWParameters = .tcp
    private var dataTransferReport: NWConnection.PendingDataTransferReport?
    private var connection: NWConnection? {
        didSet {
            oldValue?.viabilityUpdateHandler = nil
            oldValue?.stateUpdateHandler = nil
            oldValue?.forceCancel()
        }
    }
    private var qualityOfService: DispatchQoS = .userInitiated
    private var continuation: CheckedContinuation<Void, any Swift.Error>?
    private lazy var networkQueue = DispatchQueue(label: "com.haishinkit.HaishinKit.RTMPSocket.network", qos: qualityOfService)

    init() {
    }

    init(qualityOfService: DispatchQoS, securityLevel: StreamSocketSecurityLevel) {
        self.qualityOfService = qualityOfService
        switch securityLevel {
        case .ssLv2, .ssLv3, .tlSv1, .negotiatedSSL:
            parameters = .tls
        default:
            parameters = .tcp
        }
    }

    func connect(_ name: String, port: Int) async throws {
        guard !connected else {
            throw Error.invalidState
        }
        totalBytesIn = 0
        totalBytesOut = 0
        pathReport = nil
        do {
            let connection = NWConnection(to: NWEndpoint.hostPort(host: .init(name), port: .init(integerLiteral: NWEndpoint.Port.IntegerLiteralType(port))), using: parameters)
            self.connection = connection
            try await withCheckedThrowingContinuation { (checkedContinuation: CheckedContinuation<Void, Swift.Error>) in
                self.continuation = checkedContinuation
                Task {
                    try? await Task.sleep(nanoseconds: timeout * 1_000_000_000)
                    guard let continuation else {
                        return
                    }
                    continuation.resume(throwing: Error.connectionTimedOut)
                    self.continuation = nil
                    close()
                }
                connection.stateUpdateHandler = { state in
                    Task { await self.stateDidChange(to: state) }
                }
                connection.viabilityUpdateHandler = { viability in
                    Task { await self.viabilityDidChange(to: viability) }
                }
                connection.start(queue: networkQueue)
            }
        } catch {
            throw error
        }
    }

    @discardableResult
    func send(_ data: Data) -> DispatchTime? {
        guard connected else { return nil }
        queueBytesOut += data.count
        let queuedAt = DispatchTime.now()
        output.append(Write(chunks: [data], firstChunkCompleted: nil))
        return queuedAt
    }

    func send(_ type: RTMPChunkType, chunkStreamId: RTMPChunkStreamId, message: some RTMPMessage,
              mediaWriteObserver: (@Sendable (Int64) -> Void)? = nil) {
        guard connected else { return }
        let chunks = Array(outputBuffer.putMessage(type, chunkStreamId: chunkStreamId.rawValue, message: message))
        for chunk in chunks { queueBytesOut += chunk.count }
        let observer = mediaWriteObserver != nil && isCodedMedia(message) ? mediaWriteObserver : nil
        output.append(Write(chunks: chunks, firstChunkCompleted: observer))
        // Serialize the control message at the old size before switching the chunk writer.
        if let resize = message as? RTMPSetChunkSizeMessage {
            outputBuffer.chunkSize = Int(resize.size)
        }
    }

    private func isCodedMedia(_ message: some RTMPMessage) -> Bool {
        guard message.type == .video || message.type == .audio else { return false }
        let payload = message.payload
        guard let header = payload.first else { return false }
        if message.type == .video, header & 0x80 != 0 { return [1, 3].contains(header & 15) }
        if message.type == .audio, header >> 4 == 9 { return header & 15 == 1 }
        return payload.count > 1 && payload[payload.startIndex + 1] == 1
    }

    private func write(_ item: Write, to connection: NWConnection) async {
        for (index, data) in item.chunks.enumerated() {
            guard self.connection === connection, !Task.isCancelled else { return }
            do {
                try await write(data, to: connection)
            } catch {
                if self.connection === connection { close(error as? NWError) }
                return
            }
            guard self.connection === connection else { return }
            totalBytesOut += data.count
            queueBytesOut -= data.count
            if index == 0 { item.firstChunkCompleted?(streamMonotonicTime()) }
        }
    }

    func close(_ error: NWError? = nil) {
        guard connection != nil else {
            return
        }
        if let continuation {
            continuation.resume(throwing: Error.connectionNotEstablished(error))
            self.continuation = nil
        }
        connected = false
        output.cancel()
        queueBytesOut = 0
        outputBuffer.chunkSize = RTMPChunkMessageHeader.chunkSize
        connection = nil
        continuation = nil
        dataTransferReport = nil
        pathReport = nil
    }

    private func stateDidChange(to state: NWConnection.State) {
        switch state {
        case .ready:
            guard let connection, !connected else { return }
            logger.info("Connection is ready.")
            connected = true
            output.start { [weak self] chunks in
                await self?.write(chunks, to: connection)
            }
            self.dataTransferReport = connection.startDataTransferReport()
            self.continuation?.resume()
            self.continuation = nil
        case .waiting(let error):
            logger.warn("Connection waiting:", error)
            close(error)
        case .setup:
            logger.debug("Connection is setting up.")
        case .preparing:
            logger.debug("Connection is preparing.")
        case .failed(let error):
            logger.warn("Connection failed:", error)
            close(error)
        case .cancelled:
            logger.info("Connection cancelled.")
            close()
        @unknown default:
            logger.error("Unknown connection state.")
        }
    }

    private func viabilityDidChange(to viability: Bool) {
        logger.info("Connection viability changed to ", viability)
        if viability == false {
            close()
        }
    }

    private func write(_ data: Data, to connection: NWConnection) async throws {
        return try await withCheckedThrowingContinuation { continuation in
            connection.send(content: data, completion: .contentProcessed { error in
                if let error {
                    continuation.resume(throwing: error)
                    return
                }
                continuation.resume()
            })
        }
    }

    private func updateTransportStatistics() async {
        guard let connection, let dataTransferReport else {
            return
        }
        self.dataTransferReport = connection.startDataTransferReport()
        let report = await withCheckedContinuation { continuation in
            dataTransferReport.collect(queue: networkQueue) { report in
                continuation.resume(returning: report)
            }
        }
        guard connected else {
            return
        }
        pathReport = report.aggregatePathReport
    }

    func recv() async throws -> ReceivedData {
        guard let connection, connected else { throw Error.invalidState }
        let received: ReceivedData = try await withCheckedThrowingContinuation { continuation in
            connection.receive(minimumIncompleteLength: 0, maximumLength: windowSizeC) { content, _, _, error in
                if let error {
                    continuation.resume(throwing: error)
                    return
                }
                if let content {
                    continuation.resume(returning: (content, .now()))
                } else {
                    continuation.resume(throwing: Error.endOfStream)
                }
            }
        }
        guard self.connection === connection else { throw Error.invalidState }
        totalBytesIn += received.data.count
        return received
    }
}

extension RTMPSocket: NetworkTransportReporter {
    // MARK: NetworkTransportReporter
    func makeNetworkMonitor() async -> NetworkMonitor {
        return .init(self)
    }

    func makeNetworkTransportReport(resetInterval: Bool) async -> NetworkTransportReport {
        if resetInterval { await updateTransportStatistics() }
        return statisticsCounters()
    }

    func statisticsCounters() -> NetworkTransportReport {
        return .init(queueBytesOut: queueBytesOut, totalBytesIn: totalBytesIn, totalBytesOut: totalBytesOut)
    }
}
