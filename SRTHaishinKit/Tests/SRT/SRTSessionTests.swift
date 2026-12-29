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

    @Test func onlyPeerLossNotifiesTheCurrentSession() async throws {
        let uri = try #require(URL(string: "srt://:10100"))
        let session = SRTSession(uri: uri, mode: .playback, configuration: nil)
        let states = await session.readyState
        let (callbacks, events) = AsyncStream<Int>.makeStream()
        for attempt in 1...2 {
            let peer = SRTConnection()
            let accepting = Task { try await session.connect { events.yield(attempt) } }
            do {
                try await session.connection.waitUntilListening()
                try await peer.connect(URL(string: "srt://127.0.0.1:10100?conntimeo=1000"))
                try await accepting.value
                try #require(await session.connected)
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
            } catch {
                accepting.cancel()
                await peer.close()
                try await session.close()
                throw error
            }
        }
        events.finish()
        let notifications = await callbacks.collect { _ in false }
        #expect(notifications == [2])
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
