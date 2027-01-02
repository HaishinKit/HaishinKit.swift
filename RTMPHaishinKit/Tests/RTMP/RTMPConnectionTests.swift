import Foundation
import Network
import Testing

@testable import RTMPHaishinKit

@Suite struct RTMPConnectionTests {
    @Test func configurationDefaultsMatchTheInitializer() async {
        let configuration = RTMPConnectionConfiguration()
        let connection = RTMPConnection()
        #expect(configuration.requiredInterfaceType == nil)
        #expect(await connection.requiredInterfaceType == nil)
        #expect(await connection.swfUrl == configuration.swfUrl)
        #expect(await connection.pageUrl == configuration.pageUrl)
        #expect(await connection.flashVer == configuration.flashVer)
        #expect(await connection.fourCcList == configuration.fourCcList)
        #expect(await connection.capsEx == configuration.capsEx)
        #expect(await connection.timeout == configuration.timeout)
        #expect(await connection.requestTimeout == configuration.requestTimeout)
        #expect(await connection.chunkSize == configuration.chunkSize)
        #expect(await connection.qualityOfService == configuration.qualityOfService)
    }

    @Test func requiredInterfaceTypeThroughTheConfiguration() async {
        var configuration = RTMPConnectionConfiguration()
        configuration.requiredInterfaceType = .cellular
        configuration.timeout = 30
        let connection = RTMPConnection(configuration: configuration)
        #expect(await connection.requiredInterfaceType == .cellular)
        #expect(await connection.timeout == 30)
    }

    @Test func theExistingInitializerKeepsItsFunctionType() async {
        let make: (String?, String?, String, [String]?, AMFObject?, AMFObject?, Int, Int, UInt64, Int, DispatchQoS) -> RTMPConnection =
            RTMPConnection.init(swfUrl:pageUrl:flashVer:fourCcList:videoFourCcInfoMap:audioFourCcInfoMap:capsEx:timeout:requestTimeout:chunkSize:qualityOfService:)
        let connection = make(nil, nil, RTMPConnection.defaultFlashVer, nil, nil, nil, 0, 20, RTMPConnection.defaultRequestTimeout, RTMPConnection.defaultChunkSizeS, .userInitiated)
        #expect(await connection.timeout == 20)
        #expect(await connection.fourCcList == nil)
        #expect(await connection.requiredInterfaceType == nil)
    }

    @Test(arguments: ["rtmp:/", "rtmps:/", "rtmp:/localhost/live", "rtmps:/localhost/live", "rtmp:///live", "rtmps://"])
    func rejectsMalformedURL(_ command: String) async {
        let connection = RTMPConnection()
        await #expect {
            _ = try await connection.connect(command)
        } throws: { error in
            guard case RTMPConnection.Error.unsupportedCommand(let value) = error else {
                return false
            }
            return value == command
        }
        #expect(await connection.connected == false)
        #expect(await connection.uri == nil)
    }

    @Test func releaseWhenClose() async throws {
        weak var weakConnection: RTMPConnection?
        _ = try? await {
            let connection = RTMPConnection()
            _ = try await connection.connect("rtmp://localhost:19350/live")
            try await connection.close()
            weakConnection = connection
        }()
        #expect(weakConnection == nil)
    }

    private func listen(on queue: DispatchQueue) async throws -> (NWListener, AsyncStream<NWConnection>, String) {
        let listener = try NWListener(using: .tcp)
        let (states, stateUpdates) = AsyncStream<NWListener.State>.makeStream()
        let (peers, newPeers) = AsyncStream<NWConnection>.makeStream()
        listener.stateUpdateHandler = { state in stateUpdates.yield(state) }
        listener.newConnectionHandler = { peer in newPeers.yield(peer) }
        listener.start(queue: queue)
        for await state in states {
            if case .ready = state { break }
            if case .failed(let error) = state { throw error }
        }
        let port = try #require(listener.port)
        return (listener, peers, "rtmp://127.0.0.1:\(port.rawValue)/live")
    }

    @Test(.timeLimit(.minutes(1)), arguments: [true, false])
    func handshakeDurationIsRetainedUntilNextAttempt(fragmented: Bool) async throws {
        let queue = DispatchQueue(label: "RTMPConnectionTests.handshake")
        let (listener, peers, url) = try await listen(on: queue)
        defer { listener.cancel() }
        let connection = RTMPConnection()
        var connections = peers.makeAsyncIterator()
        let packetSize = RTMPHandshake.sigSize
        var serverHandshake = Data(count: 1 + 2 * packetSize)
        serverHandshake[0] = RTMPHandshake.protocolVersion

        let firstAttempt = Task { try await connection.connect(url) }
        let firstPeer = try #require(await connections.next())
        firstPeer.start(queue: queue)
        defer { firstPeer.cancel() }
        try await receive(1 + packetSize, from: firstPeer)
        #expect(await connection.handshakeDuration == nil)
        if fragmented {
            let split = 2 + packetSize
            try await send(Data(serverHandshake.prefix(split)), to: firstPeer)
            try await receive(packetSize, from: firstPeer)
            #expect(await connection.handshakeDuration == nil)
            try await send(Data(serverHandshake.dropFirst(split)), to: firstPeer)
        } else {
            try await send(serverHandshake, to: firstPeer)
            try await receive(packetSize, from: firstPeer)
        }
        // The RTMP connect command follows handshake completion.
        try await receive(1, from: firstPeer)
        let duration = try #require(await connection.handshakeDuration)
        #expect(duration > 0)
        try await connection.close()
        _ = await firstAttempt.result
        #expect(await connection.handshakeDuration == duration)

        let secondAttempt = Task { try await connection.connect(url) }
        let secondPeer = try #require(await connections.next())
        secondPeer.start(queue: queue)
        defer { secondPeer.cancel() }
        try await receive(1 + packetSize, from: secondPeer)
        try await send(Data(serverHandshake.prefix(2 + packetSize)), to: secondPeer)
        try await receive(packetSize, from: secondPeer)
        #expect(await connection.handshakeDuration == nil)
        try await connection.close()
        _ = await secondAttempt.result
    }

    @Test(.timeLimit(.minutes(1)))
    func socketAndStreamPreserveMessageOrder() async throws {
        let queue = DispatchQueue(label: "RTMPConnectionTests.order")
        let (listener, peers, url) = try await listen(on: queue)
        defer { listener.cancel() }
        let connection = RTMPConnection()
        let attempt = Task { try await connection.connect(url) }
        var connections = peers.makeAsyncIterator()
        let peer = try #require(await connections.next())
        peer.start(queue: queue)
        defer { peer.cancel() }
        let packetSize = RTMPHandshake.sigSize
        try await receive(1 + packetSize, from: peer)
        var handshake = Data(count: 1 + 2 * packetSize)
        handshake[0] = RTMPHandshake.protocolVersion
        try await send(handshake, to: peer)
        try await receive(packetSize, from: peer)

        // Leave the connect response pending to isolate our burst from automatic commands.
        let header = try await receive(1 + RTMPChunkType.zero.headerSize, from: peer)
        let length = header[4...6].reduce(0) { ($0 << 8) | Int($1) }
        try await receive(length + (length - 1) / RTMPChunkMessageHeader.chunkSize, from: peer)
        let padding = String(repeating: "x", count: RTMPChunkMessageHeader.chunkSize)
        let messages = (0..<128).map { index in
            RTMPDataMessage(streamId: 1, objectEncoding: .amf0, timestamp: UInt32(index), handlerName: "frame", arguments: [padding, index])
        }
        let buffer = RTMPChunkBuffer()
        var expected = Data()
        // The second control packet spans two chunks at the old size. The
        // new payload fits the original allocation only without its header.
        let resizes = [RTMPSetChunkSizeMessage(size: 2), RTMPSetChunkSizeMessage(size: 140)]
        for resize in resizes {
            for chunk in buffer.putMessage(.zero, chunkStreamId: RTMPChunkStreamId.control.rawValue, message: resize) {
                expected.append(chunk)
            }
            buffer.chunkSize = Int(resize.size)
        }
        for message in messages {
            for chunk in buffer.putMessage(.zero, chunkStreamId: RTMPChunkStreamId.data.rawValue, message: message) {
                expected.append(chunk)
            }
        }
        let sender = RTMPStream(connection: connection)
        for resize in resizes { connection.doOutput(.zero, chunkStreamId: .control, message: resize) }
        await sender.submitTestBurst(messages)
        let received = try await receive(expected.count, from: peer)
        #expect(received == expected)

        // Register exactly once on this connection before the peer sends stream events.
        let stream = RTMPStream(connection: RTMPConnection())
        await connection.addStream(stream)
        let statuses = await stream.status
        var events = Data()
        var codes: [String] = []
        for index in 0..<128 {
            let full = index.isMultiple(of: 2)
            let message = RTMPUserControlMessage(event: full ? .bufferFull : .bufferEmpty, value: 0)
            codes.append((full ? RTMPStream.Code.bufferFull : .bufferEmpty).rawValue)
            for chunk in buffer.putMessage(.zero, chunkStreamId: RTMPChunkStreamId.control.rawValue, message: message) {
                events.append(chunk)
            }
        }
        try await send(events, to: peer)
        var observed: [String] = []
        for await status in statuses.prefix(codes.count) { observed.append(status.code) }
        #expect(observed == codes)
        try await connection.close()
        _ = await attempt.result
    }

    @discardableResult
    private func receive(_ count: Int, from peer: NWConnection) async throws -> Data {
        let received = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Data, any Error>) in
                peer.receive(minimumIncompleteLength: count, maximumLength: count) { data, _, _, error in
                    if let error {
                        continuation.resume(throwing: error)
                    } else {
                        continuation.resume(returning: data ?? Data())
                    }
                }
            }
        } onCancel: {
            peer.cancel()
        }
        try #require(received.count == count)
        return received
    }

    private func send(_ data: Data, to peer: NWConnection) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            peer.send(content: data, completion: .contentProcessed { error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume()
                }
            })
        }
    }
}

private extension RTMPStream {
    func submitTestBurst(_ messages: [RTMPDataMessage]) {
        for message in messages {
            doOutput(.zero, chunkStreamId: .data, message: message)
        }
    }
}
