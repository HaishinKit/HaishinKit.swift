import Foundation
import HaishinKit
import libsrt
@testable import SRTHaishinKit
import Testing

@Suite struct SRTSocketEpollTests {
    private enum Failure: Error {
        case timedOut
    }

    @Test func stalledSendAllowsOptionChangesReportsAndClose() async throws {
        try await withConnectedSockets(port: 10006) { sender, _ in
            let size = SRTSocket.payloadSize * 256
            try await sender.send(Data(count: size))
            try await Self.waitForFullSendBuffer(sender)

            // Changing an option also needs libsrt's send lock. A blocking send
            // on a separate queue would still stall this call.
            try await sender.setSocketOption(.init(name: .maxbw, value: 1_000_000))
            #expect(try await sender.getSocketOption(.maxbw).intValue == 1_000_000)
            let report = try await sender.makeNetworkTransportReport()
            #expect(report.totalBytesOut > 0)
            // The peer has only 128 KiB of receive space and never reads.
            // The native send buffer alone cannot account for this backlog.
            #expect(report.queueBytesOut > size / 2)
            await sender.stopRunning()
            #expect(try await sender.makeNetworkTransportReport().queueBytesOut == 0)
        }
    }

    @Test func smallMSSKeepsEachMessageInOneSendBufferSlot() async throws {
        try await withConnectedSockets(port: 10023, options: "&mss=1280&tsbpdmode=0", sendBuffer: 64_500) { sender, receiver in
            // At MSS 1280 a message fits six 188-byte TS packets. If it needs two
            // slots, OUT can fire repeatedly with just one free slot and no progress.
            let first = Data(repeating: 1, count: TSPacket.size * 6)
            let last = Data(repeating: 2, count: TSPacket.size)
            try await sender.send(first + last)
            var iterator = receiver.inputs.makeAsyncIterator()
            let head = try #require(await iterator.next())
            try #require(head == first)
            let tail = try #require(await iterator.next())
            #expect(tail == last)
            try await sender.send(Data(count: SRTSocket.payloadSize * 256))
            try await Self.waitForFullSendBuffer(sender)
            #expect(await sender.isRunning)
        }
    }

    @Test func resumedSendPreservesMessageOrderAndDrainsBacklog() async throws {
        try await withConnectedSockets(port: 10007) { sender, receiver in
            let packets = (0..<256).map { Data(repeating: UInt8($0), count: SRTSocket.payloadSize) }
            var data = Data()
            for packet in packets {
                data.append(packet)
            }
            try await sender.send(data)
            try await Self.waitForFullSendBuffer(sender)
            let tail = Data([0x01, 0x02])
            try await sender.send(tail)

            var iterator = receiver.inputs.makeAsyncIterator()
            for expected in packets + [tail] {
                let received = try #require(await iterator.next())
                try #require(received == expected)
            }
            // Allow the last ACK to reach the sender while it remains open.
            while try await sender.makeNetworkTransportReport().queueBytesOut != 0 {
                try await Task.sleep(for: .milliseconds(10))
            }
            #expect(await sender.status == .connected)
        }
    }

    @Test func idleReceiveResumesAndFinishesOnLocalClose() async throws {
        try await withConnectedSockets(port: 10008) { sender, receiver in
            var iterator = receiver.inputs.makeAsyncIterator()
            for packet in [Data([0x01]), Data([0x02])] {
                try await sender.send(packet)
                let received = try #require(await iterator.next())
                #expect(received == packet)
            }
            // Leave the peer open so only a local close can finish the idle read.
            async let pending = Self.nextPacket(receiver)
            try await Task.sleep(for: .milliseconds(50))
            await receiver.stopRunning()
            let end = await pending
            #expect(end == nil)
        }
    }

    @Test func cancellingIdleReadAllowsAnotherRead() async throws {
        try await withConnectedSockets(port: 10009) { sender, receiver in
            let pending = Task { await Self.nextPacket(receiver) }
            try await Task.sleep(for: .milliseconds(50))
            pending.cancel()
            #expect(await pending.value == nil)
            #expect(await receiver.isRunning)
            let packet = Data([1, 2, 3])
            try await sender.send(packet)
            #expect(await Self.nextPacket(receiver) == packet)
        }
    }

    @Test func stalledWriteDoesNotBlockReadsOnSameSocket() async throws {
        try await withConnectedSockets(port: 10010) { sender, receiver in
            try await sender.send(Data(count: SRTSocket.payloadSize * 256))
            try await Self.waitForFullSendBuffer(sender)
            async let pending = Self.nextPacket(sender)
            let reply = Data([1, 2, 3])
            try await receiver.send(reply)
            let received = await pending
            #expect(received == reply)
            #expect(try await sender.makeNetworkTransportReport().queueBytesOut > 0)
        }
    }

    @Test func timeoutOnAnotherConnectionPreservesPendingRead() async throws {
        try await withConnectedSockets(port: 10034) { caller, peer in
            // The caller has no receive deadline. The shared poll must handle a
            // new deadline and retire both sockets of the other pair independently.
            async let pending = Self.nextPacket(caller)
            try await withConnectedSockets(port: 10035) { _, receiver in
                try await receiver.setSocketOption(.init(name: .rcvtimeo, value: 150))
                #expect(await Self.nextPacket(receiver) == nil)
                #expect(await !receiver.isRunning)
            }
            let packet = Data([0x47, 0x01, 0x02])
            try await peer.send(packet)
            let received = await pending
            #expect(received == packet)
            #expect(await caller.status == .connected)
        }
    }

    @Test func sendTimeoutClearsBacklog() async throws {
        try await withConnectedSockets(port: 10011) { sender, _ in
            try await sender.setSocketOption(.init(name: .sndtimeo, value: 300))
            try await sender.send(Data(count: SRTSocket.payloadSize * 256))
            try await Self.waitForFullSendBuffer(sender)
            while await sender.isRunning {
                try await Task.sleep(for: .milliseconds(10))
            }
            #expect(try await sender.makeNetworkTransportReport().queueBytesOut == 0)
        }
    }

    @Test func receiveTimeoutClosesIdleSocket() async throws {
        try await withConnectedSockets(port: 10012) { _, receiver in
            try await receiver.setSocketOption(.init(name: .rcvtimeo, value: 150))
            let start = ContinuousClock.now
            #expect(await Self.nextPacket(receiver) == nil)
            #expect(ContinuousClock.now - start >= .milliseconds(150))
            #expect(await !receiver.isRunning)
        }
    }

    @Test func connectedSocketsStayNonblocking() async throws {
        try await withConnectedSockets(port: 10013) { caller, accepted in
            for socket in [caller, accepted] {
                for name in [SRTSocketOption.Name.sndsyn, .rcvsyn] {
                    let option = try await socket.getSocketOption(name)
                    #expect(!option.boolValue)
                    await #expect(throws: SRTSocketOption.Error.self) {
                        try await socket.setSocketOption(.init(name: name, value: 1))
                    }
                }
            }
        }
    }

    private static func nextPacket(_ socket: SRTSocket) async -> Data? {
        var iterator = socket.inputs.makeAsyncIterator()
        return await iterator.next()
    }

    private static func waitForFullSendBuffer(_ sender: SRTSocket) async throws {
        while true {
            let report = try await sender.makeNetworkTransportReport()
            // Wait for the peer to advertise a zero window as well. A burst
            // alone can briefly exhaust the local buffer before the first ACK.
            let window = try await sender.getPerformanceData(resetInterval: false)?.pktFlowWindow
            let events = try await sender.getSocketOption(.event).intValue
            if report.totalBytesOut > 0 && window == 0 && events & Int(SRT_EPOLL_OUT.rawValue) == 0 {
                return
            }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    private func withConnectedSockets(
        port: Int,
        options: String = "",
        sendBuffer: Int = 65_536,
        operation: @escaping @Sendable (SRTSocket, SRTSocket) async throws -> Void
    ) async throws {
        try #require(srt_startup() >= 0)
        defer { srt_cleanup() }
        // Limit native waits as a fallback if a regression blocks the executor.
        let endpoint = "srt://127.0.0.1:\(port)?tlpktdrop=0&latency=20&sndsyn=1&rcvsyn=1" + options
        let local = try #require(SRTSocketURL(URL(string: endpoint + "&mode=listener&adapter=127.0.0.1&rcvbuf=131072&rcvtimeo=10000")))
        let remote = try #require(SRTSocketURL(URL(string: endpoint + "&sndbuf=\(sendBuffer)&sndtimeo=10000&conntimeo=2000")))
        let listener = SRTSocket()
        let sender = SRTSocket()
        var receiver: SRTSocket?
        do {
            try await listener.open(local)
            try await sender.open(remote)
            let peer = try await listener.accept(local.options)
            receiver = peer
            await listener.stopRunning()
            try await withThrowingTaskGroup(of: Void.self) { group in
                group.addTask { try await operation(sender, peer) }
                group.addTask {
                    try await Task.sleep(for: .seconds(5))
                    throw Failure.timedOut
                }
                defer { group.cancelAll() }
                _ = try await group.next()
            }
        } catch {
            await receiver?.stopRunning()
            await sender.stopRunning()
            await listener.stopRunning()
            throw error
        }
        await receiver?.stopRunning()
        await sender.stopRunning()
    }
}
