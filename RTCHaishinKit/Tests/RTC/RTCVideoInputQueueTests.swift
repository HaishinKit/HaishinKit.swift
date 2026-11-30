import Foundation
import Testing
@testable import RTCHaishinKit

@Suite struct RTCVideoInputQueueTests {
    @Test func receiverCallbacksKeepTheirOrderAcrossAsyncActorHops() async throws {
        let queue = RTCVideoInputQueue()
        let log = RTCVideoInputTestLog()
        let gate = AsyncStream<Void>.makeStream()
        defer { gate.continuation.finish() }
        queue.setEnabled(true)
        queue.append { _ in
            await log.append(-1)
            for await _ in gate.stream { break }
            await log.append(0)
        }
        for index in 1...3 { queue.append { _ in await log.append(index) } }
        try await wait(log, count: 1)
        #expect(await log.values == [-1])
        gate.continuation.yield(())
        try await wait(log, count: 5)
        #expect(await log.values == [-1, 0, 1, 2, 3])
    }

    @Test func restartingReceptionRejectsQueuedWorkFromTheOldRun() async throws {
        let queue = RTCVideoInputQueue()
        let log = RTCVideoInputTestLog()
        let gate = AsyncStream<Void>.makeStream()
        defer { gate.continuation.finish() }
        queue.setEnabled(true)
        queue.append { generation in
            await log.append(-1)
            for await _ in gate.stream { break }
            if queue.isCurrent(generation) { await log.append(0) }
        }
        queue.append { _ in await log.append(1) }
        try await wait(log, count: 1)
        queue.setEnabled(false)
        queue.setEnabled(true)
        queue.append { _ in await log.append(2) }
        gate.continuation.yield(())
        try await wait(log, count: 2)
        #expect(await log.values == [-1, 2])
    }

    private func wait(_ log: RTCVideoInputTestLog, count: Int) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while await log.values.count < count, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(1))
        }
        try #require(await log.values.count == count)
    }
}
