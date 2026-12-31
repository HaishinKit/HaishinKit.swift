import Dispatch
import Testing
@testable import HaishinKit

@Suite struct MediaQueueTests {
    // Count actor jobs instead of depending on scheduler timing or wall-clock deadlines.
    private final class TurnExecutor: SerialExecutor, @unchecked Sendable {
        private let queue = DispatchQueue(label: "MediaQueueTests.turns")
        private var turn = 0

        var currentTurn: Int {
            dispatchPrecondition(condition: .onQueue(queue))
            return turn
        }

        func enqueue(_ job: UnownedJob) {
            queue.async { [self] in
                turn += 1
                job.runSynchronously(on: asUnownedSerialExecutor())
            }
        }
    }

    private actor BatchReceiver {
        nonisolated let executor = TurnExecutor()
        nonisolated var unownedExecutor: UnownedSerialExecutor { executor.asUnownedSerialExecutor() }
        private(set) var items: [Int] = []
        private(set) var turns: [Int: Int] = [:]

        func submit(_ queue: MediaQueue<Int>, size: Int, count: Int) {
            // Hold the receiver until every value is waiting in the same snapshot.
            queue.startBatched(on: self, maxBatchSize: size) { receiver, item in
                receiver.items.append(item)
                receiver.turns[receiver.executor.currentTurn, default: 0] += 1
            }
            for item in 0..<count { queue.append(item) }
        }
    }

    @Test(.timeLimit(.minutes(1)), arguments: [1, 16, 64])
    func limitsConsecutiveDeliveryWithoutDroppingSamples(size: Int) async {
        let queue = MediaQueue<Int>()
        let receiver = BatchReceiver()
        await receiver.submit(queue, size: size, count: 257)
        await queue.flush()
        #expect(await receiver.items == Array(0..<257))
        #expect(await receiver.turns.values.max() == size)
        await queue.finish()
    }

    private actor Values {
        private(set) var items: [Int] = []
        func add(_ item: Int) { items.append(item) }

        func submitWhileIsolated(_ queue: MediaQueue<Int>) {
            queue.start(on: self) { $0.add($1) }
            queue.append(-999)
            queue.cancel()
            queue.start(on: self) { $0.add($1) }
            queue.setVideoLimit(2)
            for index in 1...100 {
                queue.append(index)
                queue.append(-index)
            }
        }
    }

    @Test func actorConsumerDropsCancelledWorkAndLimitsOnlyWaitingVideo() async {
        let queue = MediaQueue<Int>(isVideo: { $0 > 0 })
        let values = Values()
        await values.submitWhileIsolated(queue)
        await queue.finish()
        #expect(await values.items == (1...98).map { -$0 } + [99, -99, 100, -100])
    }

    @Test(.timeLimit(.minutes(1)))
    func cancellingMidBatchDoesNotDeliverTheTailAfterRestart() async {
        let queue = MediaQueue<Int>()
        let values = Values()
        let stopped = AsyncStream<Void>.makeStream()
        func submit(to receiver: isolated Values) {
            queue.startBatched(on: receiver, maxBatchSize: 4) { receiver, item in
                receiver.add(item)
                if item == 7 {
                    queue.cancel()
                    stopped.continuation.finish()
                }
            }
            for item in 0..<128 { queue.append(item) }
        }
        await submit(to: values)
        await queue.flush()
        for await _ in stopped.stream {}
        queue.startBatched(on: values, maxBatchSize: 4) { $0.add($1) }
        queue.append(128)
        await queue.finish()
        #expect(await values.items == Array(0..<8) + [128])
    }

    @Test(.timeLimit(.minutes(1)))
    func suspendedActorDeliveryPreservesOrderAcrossBatches() async {
        let queue = MediaQueue<Int>()
        let values = Values()
        let started = AsyncStream<Void>.makeStream()
        let resume = AsyncStream<Void>.makeStream()
        queue.startBatched(on: values, maxBatchSize: 1) { receiver, value in
            if value == 0 {
                started.continuation.finish()
                for await _ in resume.stream {}
            }
            receiver.add(value)
        }
        queue.append(0)
        for await _ in started.stream {}
        queue.append(1)
        queue.append(2)
        #expect(await values.items.isEmpty)
        resume.continuation.finish()
        await queue.flush()
        #expect(await values.items == [0, 1, 2])
        await queue.finish()
    }

    @Test func drainsInSubmissionOrderAndIsolatesRuns() async {
        let queue = MediaQueue<Int>()
        let values = Values()
        queue.append(-1)
        queue.start { await values.add($0) }
        for index in 0..<1024 { queue.append(index) }
        await queue.flush()
        #expect(await values.items == Array(0..<1024))
        queue.append(1024)
        await queue.finish()
        queue.append(-2)
        queue.start { await values.add($0) }
        queue.append(1025)
        await queue.finish()
        #expect(await values.items == Array(0..<1026))
    }

    @Test func boundedVideoLeavesAudioInPlace() async {
        let queue = MediaQueue<Int>(isVideo: { $0 > 0 })
        queue.setVideoLimit(2)
        let values = Values()
        let gate = AsyncStream<Void>.makeStream()
        let started = AsyncStream<Void>.makeStream()
        queue.start { item in
            if item == 0 {
                started.continuation.finish()
                for await _ in gate.stream {}
            }
            await values.add(item)
        }
        queue.append(0)
        for await _ in started.stream {}
        for index in 1...100 {
            queue.append(index)
            queue.append(-index)
        }
        gate.continuation.finish()
        await queue.finish()
        #expect(await values.items == (0...98).map { -$0 } + [99, -99, 100, -100])
    }
}
