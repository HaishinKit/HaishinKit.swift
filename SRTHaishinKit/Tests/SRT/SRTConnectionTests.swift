import Foundation
import Testing

import libsrt
@testable import SRTHaishinKit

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

    @Test func streamid_success() async throws {
        try await withListener("srt://:10000?streamid=test") { connection, accepting in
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
        try await withListener("srt://:10003") { connection, accepting in
            try await connection.connect(URL(string: "srt://127.0.0.1:10003?sndbuf=3000000&rcvbuf=3000000&ipttl=32&conntimeo=1000"))
            try await accepting.value
            let sent = try await connection.getSocketOption(.sndbuf)?.intValue ?? 0
            #expect(abs(sent - 3_000_000) < 1500)
            let received = try await connection.getSocketOption(.rcvbuf)?.intValue ?? 0
            #expect(abs(received - 3_000_000) < 1500)
            #expect(try await connection.getSocketOption(.ipttl)?.intValue == 32)
        }
    }

    @Test func slowLinkReportsItsBacklogAndCloses() async throws {
        let listener = SRTConnection()
        let connection = SRTConnection()
        let accepting = Task { try await listener.connect(URL(string: "srt://:10006?tlpktdrop=0")) }
        for _ in 0..<100 where await listener.uri == nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        try await connection.connect(URL(string: "srt://127.0.0.1:10006?tlpktdrop=0&conntimeo=1000"))
        try await accepting.value
        let socket = try #require(await connection.socket)
        // The listener never reads, so its buffer and then ours fill up and srt_sendmsg blocks.
        let size = 40_000_000
        try await socket.send(Data(count: size))
        try await Task.sleep(for: .seconds(2))
        // Ends the blocked send if the socket is stuck in it, so that a failure is not a hang.
        let release = Task {
            try await Task.sleep(for: .seconds(3))
            await listener.close()
        }
        let started = ContinuousClock.now
        let report = await socket.makeNetworkTransportReport()
        await connection.close()
        #expect(ContinuousClock.now - started < .seconds(1))
        // Everything but what the listener's 8192-packet buffer took.
        #expect(report.queueBytesOut > size - 8192 * SRTSocket.payloadSize - 1_000_000)
        release.cancel()
        await listener.close()
    }

    @Test func rejectsMismatchedPassphrase() async throws {
        try await withListener("srt://:10001?passphrase=listener-password") { connection, _ in
            await #expect(throws: SRTConnection.Error.self) {
                try await connection.connect(URL(string: "srt://127.0.0.1:10001?passphrase=different-password&conntimeo=1000"))
            }
            #expect(await connection.connected == false)
        }
    }

    private func withListener(
        _ uri: String,
        operation: (SRTConnection, Task<Void, any Error>) async throws -> Void
    ) async throws {
        let listener = SRTConnection()
        let connection = SRTConnection()
        let accepting = Task { try await listener.connect(URL(string: uri)) }
        do {
            // Wait for bind/listen before starting the caller, without blocking an executor thread.
            for _ in 0..<100 where await listener.uri == nil {
                try await Task.sleep(for: .milliseconds(10))
            }
            try #require(await listener.uri != nil)
            try await operation(connection, accepting)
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
