import Foundation
import HaishinKit
@testable import SRTHaishinKit
import Testing

@Suite struct SRTSessionTests {
    @Test func sessionClosesWithoutRetryingACancelledConnect() async throws {
        let uri = try #require(URL(string: "srt://127.0.0.1:10031?conntimeo=100"))
        let session = SRTSession(uri: uri, mode: .playback, configuration: nil)
        let states = await session.readyState
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            try await session.connect {}
        }
        await #expect(throws: CancellationError.self) { try await task.value }
        let values = await states.collect { $0.count > 1 && $0.last == .closed }
        #expect(values == [.closed, .connecting, .closed])
    }

    @Test(arguments: [StreamSessionMode.playback, .publish])
    func onlyPeerLossNotifiesTheCurrentSession(_ mode: StreamSessionMode) async throws {
        let port = mode == .playback ? 10100 : 10104
        let uri = try #require(URL(string: "srt://:\(port)"))
        let session = SRTSession(uri: uri, mode: mode, configuration: nil)
        let stream = try #require(await session.stream as? SRTStream)
        let states = await session.readyState
        let lifecycle = await session.events()
        let (callbacks, events) = AsyncStream<Int>.makeStream()
        for attempt in 1...2 {
            if mode == .publish {
                await stream.setExpectedMedias([.video])
            }
            let peer = SRTConnection()
            let accepting = Task { try await session.connect { events.yield(attempt) } }
            do {
                try await session.connection.waitUntilListening()
                #expect(await session.getStatistics(resetInterval: false) == nil)
                try await peer.connect(URL(string: "srt://127.0.0.1:\(port)?conntimeo=1000"))
                try await accepting.value
                try #require(await session.connected)
                let stats = try #require(await session.getStatistics(resetInterval: false))
                #expect(stats.transportLayer == "srt_transport")
                #expect(stats.encoding != nil)
                #expect(stats.totalBytesSent == 0)
                #expect(stats.totalBytesReceived == 0)
                try #require(await stream.readyState == (mode == .publish ? .publishing : .playing))
                if attempt == 1 {
                    try await session.close()
                }
                await peer.close()
                let values = await states.collect { $0.contains(.open) && $0.last == .closed }
                if attempt == 1 {
                    try #require(values == [.closed, .connecting, .open, .closing, .closed])
                } else {
                    try #require(values == [.connecting, .open, .closed])
                }
                #expect(await !session.connected)
                #expect(await session.getStatistics(resetInterval: true) == nil)
                #expect(await stream.readyState == .idle)
            } catch {
                accepting.cancel()
                await peer.close()
                try await session.close()
                throw error
            }
        }
        let observed = await lifecycle.collect { $0.count == 8 }
        let start = mode == .publish ? "publish_started" : "playback_started"
        let cycle = ["connection_attempt", "connection_success", start, "session_closed"]
        #expect(observed.map(\.name) == cycle + cycle)
        #expect(Set(observed.map(\.attemptId)).count == 2)
        #expect(observed.compactMap(\.reason) == ["client_closed", "transport_closed"])
        events.finish()
        let notifications = await callbacks.collect { _ in false }
        #expect(notifications == [2])
    }

    @Test func receiveTimeoutStopsPlaybackAndNotifiesOnce() async throws {
        let uri = try #require(URL(string: "srt://:10106?rcvtimeo=200"))
        let session = SRTSession(uri: uri, mode: .playback, configuration: nil)
        let stream = try #require(await session.stream as? SRTStream)
        let states = await session.readyState
        let statuses = await session.connection.status
        let (callbacks, events) = AsyncStream<Void>.makeStream()
        let peer = SRTConnection()
        let accepting = Task { try await session.connect { events.yield() } }
        do {
            try await session.connection.waitUntilListening()
            try await peer.connect(URL(string: "srt://127.0.0.1:10106?conntimeo=1000"))
            try await accepting.value
            // Keep the peer open and silent so only the local receive deadline expires.
            let changes = await states.collect { $0.count > 1 && $0.last == .closed }
            try #require(changes == [.closed, .connecting, .open, .closed])
            let socketChanges = await statuses.collect { $0.count > 1 && $0.last == .closed }
            #expect(socketChanges == [.closed, .connecting, .listening, .connected, .broken, .closing, .closed])
            #expect(await !session.connected)
            #expect(await stream.readyState == .idle)
            events.finish()
            let notifications: [Void] = await callbacks.collect { _ in false }
            #expect(notifications.count == 1)
        } catch {
            accepting.cancel()
            await peer.close()
            try await session.close()
            throw error
        }
        await peer.close()
    }

    @Test func retryLimitAppliesToEachConnect() async throws {
        // A short passphrase fails before contacting a peer.
        let uri = try #require(URL(string: "srt://127.0.0.1:10105?passphrase=short"))
        let statuses: AsyncStream<SRTSocketStatus>
        let states: AsyncStream<StreamSessionReadyState>
        do {
            let session = SRTSession(uri: uri, mode: .playback, configuration: nil)
            statuses = await session.connection.status
            states = await session.readyState
            for retries in [1, 0] {
                await session.setMaxRetryCount(retries)
                await #expect(throws: SRTConnection.Error.self) {
                    try await session.connect { Issue.record("Failed setup reported a disconnect") }
                }
                if retries == 1 {
                    let attempts = await statuses.collect { $0.count == 5 }
                    try #require(attempts == [.closed, .connecting, .closed, .connecting, .closed])
                }
            }
        }
        // Releasing the session finishes the subscription, exposing any extra attempts.
        let remaining = await statuses.collect { _ in false }
        #expect(remaining == [.connecting, .closed])
        let changes = await states.collect { $0.count == 5 }
        #expect(changes == [.closed, .connecting, .closed, .connecting, .closed])
    }

    @Test func closingDuringRetrySeparatesTheNextBroadcast() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let session = SRTSession(uri: URL(string: "srt://127.0.0.1:10187?passphrase=short")!, mode: .playback, configuration: nil)
        let recorder = try StreamSessionRecorder(directory: directory)
        try await recorder.start(session: session, metadata: .init(protocol: "SRT", videoCodec: "H.264", audioCodec: "AAC", targetVideoBitrate: 0))
        for _ in 0..<2 {
            let events = await session.events()
            let connecting = Task { try await session.connect {} }
            let observed = await events.collect { $0.last?.reason == "connection_failed" }
            try await session.close()
            _ = await connecting.result
            try #require(observed.last?.name == "session_closed")
        }
        await recorder.stop()
        #expect(try await recorder.store.list().count == 2)
    }

    @Test func cancellingAcceptAllowsImmediateReuse() async throws {
        let uri = try #require(URL(string: "srt://:10103"))
        let session = SRTSession(uri: uri, mode: .playback, configuration: nil)
        for _ in 0..<2 {
            let status = await session.connection.status
            let (completion, result) = AsyncStream<Bool>.makeStream()
            let connecting = Task {
                do {
                    try await session.connect { Issue.record("Cancellation reported a disconnect") }
                    result.yield(false)
                } catch {
                    result.yield(error is CancellationError)
                }
            }
            let changes = await status.collect { $0.last == .listening }
            connecting.cancel()
            let cancelled = await completion.collect { !$0.isEmpty }
            if cancelled.isEmpty { try await session.close() }
            try #require(changes == [.closed, .connecting, .listening])
            try #require(cancelled == [true])
        }
    }

    @Test(arguments: [SRTSocketStatus.listening, .closed])
    func closeInterruptsPendingAcceptAndRetry(_ target: SRTSocketStatus) async throws {
        // A short passphrase fails socket setup and starts the session's retry delay.
        let endpoint = target == .listening ? "srt://:10101" : "srt://127.0.0.1:10102?passphrase=short"
        let uri = try #require(URL(string: endpoint))
        let session = SRTSession(uri: uri, mode: .playback, configuration: nil)
        let states = await session.readyState
        let status = await session.connection.status
        let (completion, result) = AsyncStream<Bool>.makeStream()
        let connecting = Task {
            do {
                try await session.connect { Issue.record("Explicit close reported a disconnect") }
                result.yield(false)
            } catch {
                result.yield(true)
            }
        }
        let changes = await status.collect { $0.count > 1 && $0.last == target }
        try await session.close()
        let interrupted = await completion.collect { !$0.isEmpty }
        if interrupted.isEmpty {
            connecting.cancel()
            await session.connection.close()
        }
        #expect(changes == [.closed, .connecting, target])
        #expect(interrupted == [true])
        #expect(await session.connection.uri == nil)
        let values = await states.collect { $0.count > 1 && $0.last == .closed }
        #expect(values == [.closed, .connecting, .closing, .closed])
    }
}
