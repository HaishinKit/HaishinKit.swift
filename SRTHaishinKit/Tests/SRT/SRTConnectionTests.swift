import Combine
import Foundation
import HaishinKit
@testable import SRTHaishinKit
import Testing

extension AsyncStream where Element: Sendable {
    func collect(until done: @escaping @Sendable ([Element]) -> Bool) async -> [Element] {
        await withTaskGroup(of: [Element].self) { group in
            group.addTask {
                var values: [Element] = []
                for await status in self {
                    values.append(status)
                    if done(values) { break }
                }
                return values
            }
            group.addTask {
                try? await Task.sleep(for: .seconds(2))
                return []
            }
            defer { group.cancelAll() }
            return await group.next() ?? []
        }
    }
}

extension SRTConnection {
    func waitUntilListening() async throws {
        let values = await status.collect { $0.last == .listening }
        try #require(values.last == .listening)
    }
}

@Suite struct SRTConnectionTests {
    @Test(arguments: ["srt:/", "srt:/localhost:9000", "srt:localhost:9000"])
    func rejectsMalformedURL(_ value: String) async throws {
        let uri = try #require(URL(string: value))
        let connection = SRTConnection()
        await #expect {
            try await connection.connect(uri)
        } throws: { error in
            guard case SRTConnection.Error.unsupportedUri(let value) = error else {
                return false
            }
            return value == uri
        }
        #expect(await connection.connected == false)
        #expect(await connection.uri == nil)
    }

    @Test(.timeLimit(.minutes(1)))
    func nativeAndCommonStatisticsShareTheInterval() async throws {
        let sender = SRTConnection()
        #expect(try await sender.getPerformanceData(resetInterval: false) == nil)
        let options = "passphrase=statistics-test&pbkeylen=16"
        try await withListener("srt://:10189?\(options)", connection: sender) { sender, accepting, receiver in
            #expect(try await receiver.getPerformanceData(resetInterval: true) == nil)
            try await sender.connect(URL(string: "srt://127.0.0.1:10189?\(options)&conntimeo=1000"))
            try await accepting.value
            let reader = try #require(await receiver.beginPlayback(for: SRTStream(connection: receiver)))
            var iterator = reader.inputs.makeAsyncIterator()
            let payload = Data(repeating: 0x47, count: 2 * SRTSocket.payloadSize + 17)
            await sender.send(payload)
            var received = Data()
            for _ in 0..<3 {
                let chunk = try #require(await iterator.next())
                received.append(chunk)
            }
            try #require(received == payload)
            let peek = try #require(try await sender.getPerformanceData(resetInterval: false))
            #expect(peek.pktSent >= 3)
            #expect(peek.bytesSent >= payload.count)
            #expect(peek.bytesSent == peek.byteSentTotal)
            #expect(peek.sendRateMbps == peek.mbpsSendRate)
            #expect(peek.roundTripTimeMs == peek.msRTT)
            _ = await sender.updateStatistics(resetInterval: true)
            let common = try #require(await sender.getStatistics(resetInterval: false))
            #expect(common.totalPacketsSent == peek.pktSentTotal)
            #expect(common.totalBytesSent == Int64(peek.byteSentTotal))
            #expect(try await sender.getPerformanceData(resetInterval: false)?.pktSent == peek.pktSent)
            let reset = try #require(await sender.getStatistics(resetInterval: true))
            #expect(reset.totalBytesSent == common.totalBytesSent)
            let idle = try #require(try await sender.getPerformanceData(resetInterval: false))
            #expect(idle.pktSent == 0)
            #expect(idle.pktSentTotal == peek.pktSentTotal)
            let incoming = try #require(try await receiver.getPerformanceData(resetInterval: true))
            #expect(incoming.pktRecv >= 3)
            #expect(incoming.bytesReceived == incoming.byteRecvTotal)
            #expect(incoming.receiveRateMbps == incoming.mbpsRecvRate)
            #expect(incoming.receiveBufferBytes == incoming.byteRcvBuf)
            #expect(try await receiver.getPerformanceData(resetInterval: false)?.pktRecv == 0)
            #expect(await receiver.getStatistics(resetInterval: false)?.totalPacketsReceived == incoming.pktRecvTotal)
        }
        #expect(try await sender.getPerformanceData(resetInterval: true) == nil)
        #expect(await sender.getStatistics(resetInterval: false) == nil)
    }

    @Test func streamid_success() async throws {
        try await withListener("srt://:10000?streamid=test") { connection, accepting, _ in
            try await connection.connect(URL(string: "srt://127.0.0.1:10000?streamid=test&conntimeo=1000"))
            try await accepting.value
            #expect(await connection.connected)
            let streamid = try await connection.getSocketOption(.streamid)
            #expect(streamid?.stringValue == "test")
        }
    }

    @Test func appliesPreBindOptions() async throws {
        let connection = SRTConnection()
        try await connection.setSocketOption(.init(name: .sndbuf, value: "3000000"))
        let set = try await connection.getSocketOption(.sndbuf)?.intValue ?? 0
        #expect(abs(set - 3_000_000) < 1500)
        try await withListener("srt://:10003") { connection, accepting, _ in
            try await connection.connect(URL(string: "srt://127.0.0.1:10003?sndbuf=3000000&rcvbuf=3000000&ipttl=32&conntimeo=1000"))
            try await accepting.value
            let sent = try await connection.getSocketOption(.sndbuf)?.intValue ?? 0
            #expect(abs(sent - 3_000_000) < 1500)
            let received = try await connection.getSocketOption(.rcvbuf)?.intValue ?? 0
            #expect(abs(received - 3_000_000) < 1500)
            #expect(try await connection.getSocketOption(.ipttl)?.intValue == 32)
        }
    }

    @Test func rejectsMismatchedPassphrase() async throws {
        try await withListener("srt://:10001?passphrase=listener-password") { connection, _, _ in
            let status = await connection.status
            await #expect(throws: SRTConnection.Error.self) {
                try await connection.connect(URL(string: "srt://127.0.0.1:10001?passphrase=different-password&conntimeo=1000"))
            }
            #expect(await connection.connected == false)
            #expect(await connection.uri == nil)
            let values = await status.collect { $0.count > 1 && $0.last == .closed }
            #expect(values == [.closed, .connecting, .closed])
        }
    }

    @Test func cancelledConnectDoesNotReserveTheEndpoint() async {
        let connection = SRTConnection()
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            try await connection.connect(URL(string: "srt://127.0.0.1:10030?conntimeo=100"))
        }
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(await connection.uri == nil)
    }

    @Test func statusFinishesWhenTheConnectionIsReleased() async {
        let status = await SRTConnection().status
        let values = await status.collect { _ in false }
        #expect(values == [.closed])
    }

    @Test(arguments: [StreamSessionMode.publish, .playback])
    func releasingConnectionStopsAnActiveStream(_ mode: StreamSessionMode) async throws {
        let port = mode == .publish ? 10032 : 10033
        try await withListener("srt://:\(port)") { _, accepting, listener in
            let statuses = await listener.status
            let stream: SRTStream
            do {
                let owner = SRTConnection()
                try await owner.connect(URL(string: "srt://127.0.0.1:\(port)?conntimeo=1000"))
                try await accepting.value
                stream = SRTStream(connection: owner)
                switch mode {
                case .publish:
                    await stream.setExpectedMedias([.video])
                    await stream.publish()
                    try #require(await stream.readyState == .publishing)
                case .playback:
                    await stream.play()
                    try #require(await stream.readyState == .playing)
                }
                try #require(await owner.connected)
            }
            // The connection stops its streams before closing the socket.
            let values = await statuses.collect { $0.last == .closed }
            try #require(values.last == .closed)
            #expect(await stream.readyState == .idle)
        }
    }

    @Test func independentStatusSubscribersStartWithTheCurrentState() async throws {
        try await withListener("srt://:10029") { connection, accepting, listener in
            let first = await listener.status
            let second = await listener.status
            let cancelled = await listener.status
            let observer = Task { for await _ in cancelled {} }
            observer.cancel()
            await observer.value

            try await connection.connect(URL(string: "srt://127.0.0.1:10029?conntimeo=1000"))
            try await accepting.value
            await listener.close()
            for status in [first, second] {
                let values = await status.collect { $0.last == .closed }
                #expect(values == [.listening, .connected, .closing, .closed])
            }
        }
    }

    @Test func pendingListenerRejectsAnotherConnectAndOptionChanges() async throws {
        try await withListener("srt://:10027") { _, _, listener in
            #expect(await !listener.connected)
            await #expect {
                try await listener.connect(URL(string: "srt://127.0.0.1:10028?conntimeo=500"))
            } throws: { error in
                guard case SRTConnection.Error.invalidState = error else { return false }
                return true
            }
            await #expect {
                try await listener.setSocketOption(.init(name: .sndbuf, value: 3_000_000))
            } throws: { error in
                guard case SRTConnection.Error.invalidState = error else { return false }
                return true
            }
            #expect(await listener.uri?.port == 10027)
        }
    }

    @Test func idlePeerDisconnectAndReconnect() async throws {
        let connection = SRTConnection()
        let status = await connection.status
        try await withListener("srt://:10014?mode=listener&adapter=127.0.0.1&rcvtimeo=1000", connection: connection) { connection, accepting, listener in
            try await connection.connect(URL(string: "srt://127.0.0.1:10014?conntimeo=1000"))
            try await accepting.value
            try #require(await connection.connected)
            try await Self.transferPacket(from: connection, to: listener)
            // No read or write is pending. Only EPOLL_ERR can signal this disconnect.
            await listener.close()
            let values = await status.collect { $0.count > 1 && $0.last == .closed }
            try #require(values == [.closed, .connecting, .connected, .broken, .closing, .closed])
            try #require(await !connection.connected)
            #expect(await connection.uri == nil)
        }
        try await withListener("srt://:10015?mode=listener&adapter=127.0.0.1&rcvtimeo=1000", connection: connection) { connection, accepting, listener in
            try await connection.connect(URL(string: "srt://127.0.0.1:10015?conntimeo=1000&rcvtimeo=1000"))
            try await accepting.value
            try await Self.transferPacket(from: connection, to: listener)
            try await Self.transferPacket(from: listener, to: connection)
            #expect(await connection.connected)
        }
        let reconnected = await status.collect { $0.last == .closed }
        #expect(reconnected == [.connecting, .connected, .closing, .closed])
    }

    @Test func stoppingPlaybackCancelsOnlyThePendingRead() async throws {
        try await withListener("srt://:10016") { connection, accepting, _ in
            try await connection.connect(URL(string: "srt://127.0.0.1:10016?conntimeo=1000&rcvtimeo=500"))
            try await accepting.value
            let stream = SRTStream(connection: connection)
            await stream.play()
            try await Task.sleep(for: .milliseconds(50))
            async let first: Void = stream.close()
            async let second: Void = stream.close()
            _ = await (first, second)
            #expect(await stream.readyState == .idle)
            // A read left on the socket would now time out and disconnect.
            try await Task.sleep(for: .milliseconds(550))
            try #require(await connection.connected)
            await stream.play()
            #expect(await stream.readyState == .playing)
            await connection.close()
            #expect(await stream.readyState == .idle)
        }
    }

    @Test func queueOverflowClosesConnectionAndReconnectStartsEmpty() async throws {
        let connection = SRTConnection()
        try await withListener("srt://:10024?tlpktdrop=0&rcvbuf=131072", connection: connection) { connection, accepting, _ in
            try await connection.connect(URL(string: "srt://127.0.0.1:10024?tlpktdrop=0&sndbuf=65536&conntimeo=1000"))
            try await accepting.value
            // Reuse one allocation. The peer never reads and the two native buffers
            // combined cannot absorb another MiB of queued payload.
            let block = Data(count: 1024 * 1024)
            for _ in 0..<(SRTSocket.maxPendingBytes / block.count) {
                await connection.send(block)
            }
            try #require(await connection.connected)
            await connection.send(block)
            try #require(await !connection.connected)
        }
        try await withListener("srt://:10025?rcvtimeo=1000", connection: connection) { connection, accepting, listener in
            try await connection.connect(URL(string: "srt://127.0.0.1:10025?conntimeo=1000"))
            try await accepting.value
            try await Self.transferPacket(from: connection, to: listener)
            #expect(await connection.connected)
        }
    }

    @Test func closingPendingAcceptAllowsImmediateReuse() async throws {
        try await withListener("srt://:10021") { connection, accepting, _ in
            let status = await connection.status
            let pending = Task(priority: .background) {
                try await connection.connect(URL(string: "srt://:10020"))
            }
            try await connection.waitUntilListening()
            #expect(await connection.uri?.port == 10020)
            await connection.close()
            #expect(await connection.uri == nil)
            // The old accept continuation may not have returned to the actor yet.
            try await connection.setSocketOption(.init(name: .sndbuf, value: 3_000_000))
            try await connection.connect(URL(string: "srt://127.0.0.1:10021?conntimeo=1000"))
            try await accepting.value
            await #expect(throws: SRTConnection.Error.self) { try await pending.value }
            #expect(await connection.connected)
            #expect(await connection.uri?.port == 10021)
            let values = await status.collect { $0.last == .connected }
            #expect(values == [.closed, .connecting, .listening, .closing, .closed, .connecting, .connected])
        }
    }

    @Test func closingWhilePlaybackStartsReleasesTheReader() async throws {
        try await withListener("srt://:10022") { connection, accepting, _ in
            try await connection.connect(URL(string: "srt://127.0.0.1:10022?conntimeo=1000"))
            try await accepting.value
            let first = SRTStream(connection: connection)
            let next = SRTStream(connection: connection)
            for stopWithNil in [true, false] {
                let starting = Task { await first.play() }
                // A rejected buffer change tells us that play() has entered the actor.
                var entered = false
                for _ in 0..<100 {
                    do {
                        try await first.setBufferTime(0)
                        await Task.yield()
                    } catch SRTStream.Error.invalidState {
                        entered = true
                        break
                    }
                }
                try #require(entered)
                if stopWithNil {
                    await first.play(nil)
                } else {
                    await first.close()
                }
                await next.play()
                await starting.value
                #expect(await first.readyState == .idle)
                #expect(await next.readyState == .playing)
                await next.close()
            }
        }
    }

    @Test func disconnectedStartsReturnToIdle() async {
        let connection = SRTConnection()
        let stream = SRTStream(connection: connection)
        let states = await Self.recordReadyStates(of: stream) {
            await stream.publish()
            await stream.play()
        }
        #expect(states == [.idle, .publish, .idle, .play, .idle])
        await connection.close()
    }

    @Test func publishingAndPlaybackReportReadyStateTransitions() async throws {
        try await withListener("srt://:10026") { connection, accepting, _ in
            try await connection.connect(URL(string: "srt://127.0.0.1:10026?conntimeo=1000"))
            try await accepting.value
            let stream = SRTStream(connection: connection)
            await stream.setExpectedMedias([.video])
            let states = await Self.recordReadyStates(of: stream) {
                await stream.publish()
                await stream.play()
                await stream.play(nil)
                #expect(await stream.readyState == .publishing)
                await stream.publish(nil)
                await stream.play()
                await stream.publish()
                await stream.publish(nil)
                #expect(await stream.readyState == .playing)
                await stream.play(nil)
            }
            #expect(states == [.idle, .publish, .publishing, .idle, .play, .playing, .idle])
        }
    }

    @Test func playbackIsExclusiveUntilTheReaderStops() async throws {
        try await withListener("srt://:10017") { connection, accepting, _ in
            try await connection.connect(URL(string: "srt://127.0.0.1:10017?conntimeo=1000"))
            try await accepting.value
            let first = SRTStream(connection: connection)
            let next = SRTStream(connection: connection)
            await first.play()
            let states = await Self.recordReadyStates(of: next) {
                await next.play()
            }
            #expect(states == [.idle, .play, .idle])
            #expect(await first.readyState == .playing)
            #expect(await next.readyState == .idle)
            await first.play(nil)
            await next.play()
            #expect(await first.readyState == .idle)
            #expect(await next.readyState == .playing)
            await connection.close()
            #expect(await next.readyState == .idle)
        }
    }

    @Test func publishingDuringDisconnectDoesNotSurviveReconnect() async throws {
        let connection = SRTConnection()
        let stream = SRTStream(connection: connection)
        try await withListener("srt://:10018", connection: connection) { connection, accepting, _ in
            try await connection.connect(URL(string: "srt://127.0.0.1:10018?conntimeo=1000"))
            try await accepting.value
            await stream.setExpectedMedias([.video])
            await stream.publish()
            try #require(await stream.readyState == .publishing)
            // Closing the reader suspends the connection after it stops the publisher.
            let reader = SRTStream(connection: connection)
            await reader.play()
            let closing = Task { await connection.close() }
            for _ in 0..<1_000 where await stream.readyState == .publishing { await Task.yield() }
            await stream.publish()
            await closing.value
            #expect(await stream.readyState == .idle)
        }
        try await withListener("srt://:10019", connection: connection) { connection, accepting, _ in
            try await connection.connect(URL(string: "srt://127.0.0.1:10019?conntimeo=1000"))
            try await accepting.value
            await stream.setExpectedMedias([.video])
            await stream.publish()
            #expect(await stream.readyState == .publishing)
        }
    }

    private static func recordReadyStates(
        of stream: isolated SRTStream,
        during operation: @Sendable () async -> Void
    ) async -> [StreamReadyState] {
        var states: [StreamReadyState] = []
        let subscription = stream.$readyState.sink { states.append($0) }
        await operation()
        subscription.cancel()
        return states
    }

    private static func transferPacket(from sender: SRTConnection, to receiver: SRTConnection) async throws {
        let reader = try #require(await receiver.beginPlayback(for: SRTStream(connection: receiver)))
        var iterator = reader.inputs.makeAsyncIterator()
        let packet = Data([1, 2, 3])
        await sender.send(packet)
        let received = await iterator.next()
        try #require(received == packet)
    }

    private func withListener(
        _ uri: String,
        connection: SRTConnection = SRTConnection(),
        operation: (SRTConnection, Task<Void, any Error>, SRTConnection) async throws -> Void
    ) async throws {
        let listener = SRTConnection()
        let accepting = Task { try await listener.connect(URL(string: uri)) }
        do {
            try await listener.waitUntilListening()
            try await operation(connection, accepting, listener)
        } catch {
            await connection.close()
            await listener.close()
            _ = await accepting.result
            throw error
        }
        await connection.close()
        await listener.close()
        _ = await accepting.result
    }
}
