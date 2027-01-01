import CoreMedia
import Foundation

/// One FIFO and one long-lived consumer per run. Admission is synchronous.
/// Finishing detaches the run before waiting for its accepted values to drain.
package final class MediaQueue<Element: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var worker: (inbox: Inbox, task: Task<Void, Never>)?
    private var limit = 0
    private let isVideo: @Sendable (Element) -> Bool

    package init(isVideo: @escaping @Sendable (Element) -> Bool = { _ in false }) {
        self.isVideo = isVideo
    }

    deinit { cancel() }

    /// Drain a batch in one actor turn without retaining the actor between batches.
    package func start<Receiver: Actor>(on receiver: Receiver, _ consume: @escaping @Sendable (isolated Receiver, Element) -> Void) {
        startWorker { [weak receiver] inbox in
            while await inbox.waitForWork() {
                if let receiver, !Task.isCancelled {
                    await inbox.drain(on: receiver, consume)
                } else {
                    inbox.discard()
                }
            }
        }
    }

    /// Cooperatively yield between groups of values in one FIFO snapshot. This limits
    /// consecutive deliveries without limiting admission or dropping slow outputs.
    func startBatched<Receiver: Actor>(on receiver: Receiver, maxBatchSize: Int = 16, _ consume: @escaping @Sendable (isolated Receiver, Element) async -> Void) {
        precondition(maxBatchSize > 0)
        @Sendable func drain(_ inbox: Inbox, on receiver: isolated Receiver) async {
            var remaining = maxBatchSize
            var batch = inbox.takeBatch()
            for index in batch.indices {
                guard let value = batch[index].takeValue(), !Task.isCancelled else { continue }
                if remaining == 0 {
                    await Task.yield()
                    guard !Task.isCancelled else { continue }
                    remaining = maxBatchSize
                }
                await consume(receiver, value)
                remaining -= 1
            }
        }
        startWorker { [weak receiver] inbox in
            while await inbox.waitForWork() {
                if let receiver, !Task.isCancelled {
                    await drain(inbox, on: receiver)
                } else {
                    inbox.discard()
                }
            }
        }
    }

    /// Dequeue on the rendering actor so the latest image remains replaceable until rendering starts.
    /// The task retains the actor. Use start(on:) for an instance actor that owns its queue.
    func startIsolated(isolation: isolated any Actor = #isolation, _ consume: @escaping (Element) -> Void) {
        install { inbox in
            Task {
                while await inbox.waitForWork(isolation: isolation) {
                    inbox.drain(forPreview: true, consume)
                    // A continuous producer must still give the renderer a turn.
                    if inbox.hasPendingItems { await Task.yield() }
                }
            }
        }
    }

    /// For consumers that must suspend while processing a value.
    package func start(_ consume: @escaping @Sendable (Element) async -> Void) {
        startWorker { inbox in
            while await inbox.waitForWork() {
                var batch = inbox.takeBatch()
                for index in batch.indices {
                    guard let value = batch[index].takeValue(), !Task.isCancelled else { continue }
                    await consume(value)
                }
            }
        }
    }

    private func startWorker(_ run: @escaping @Sendable (Inbox) async -> Void) {
        install { inbox in Task { await run(inbox) } }
    }

    private func install(_ makeTask: (Inbox) -> Task<Void, Never>) {
        lock.withLock {
            guard worker == nil else { return }
            let inbox = Inbox()
            worker = (inbox, makeTask(inbox))
        }
    }

    /// A positive limit drops only the oldest waiting video frames.
    package func setVideoLimit(_ count: Int) {
        lock.withLock { limit = count }
    }

    package func append(_ element: Element) {
        let (inbox, limit) = lock.withLock { (worker?.inbox, limit) }
        inbox?.send(.value(element, video: isVideo(element)), limit: limit)
    }

    package func flush() async {
        guard let inbox = lock.withLock({ worker?.inbox }) else { return }
        await withCheckedContinuation { inbox.send(.barrier($0), limit: 0) }
    }

    package func finish() async {
        let current = detach()
        current?.inbox.close()
        await current?.task.value
    }

    package func cancel() {
        let current = detach()
        current?.task.cancel()
        current?.inbox.close()
        current?.inbox.discard()
    }

    private func detach() -> (inbox: Inbox, task: Task<Void, Never>)? {
        lock.withLock {
            defer { worker = nil }
            return worker
        }
    }

    private enum Item: Sendable {
        case value(Element, video: Bool)
        case barrier(CheckedContinuation<Void, Never>)
        case consumed

        var isVideo: Bool {
            if case .value(_, true) = self { return true }
            return false
        }

        // Transfer ownership out of the snapshot before calling the consumer.
        // Process barriers even after cancellation so flush() can always resume.
        mutating func takeValue() -> Element? {
            defer { self = .consumed }
            switch consume self {
            case .value(let value, _):
                return value
            case .barrier(let continuation):
                continuation.resume()
                return nil
            case .consumed:
                return nil
            }
        }
    }

    private final class Inbox: @unchecked Sendable {
        private let lock = NSLock()
        private var pending: [Item] = []
        private var videoCount = 0
        private var waiter: CheckedContinuation<Bool, Never>?
        private var closed = false

        var hasPendingItems: Bool { lock.withLock { !pending.isEmpty } }

        func send(_ item: Item, limit: Int) {
            // A buffer's deallocator can call back into the queue.
            var discarded: [Item] = []
            defer { withExtendedLifetime(discarded) {} }
            lock.withLock {
                guard !closed else {
                    if case .barrier(let continuation) = item { continuation.resume() }
                    return
                }
                if item.isVideo {
                    if limit > 0, videoCount >= limit {
                        discarded = makeRoomForVideo(limit: limit)
                    }
                    videoCount += 1
                }
                pending.append(item)
                waiter?.resume(returning: true)
                waiter = nil
            }
        }

        // Called under the inbox lock. Keep discarded buffers alive until unlock.
        private func makeRoomForVideo(limit: Int) -> [Item] {
            // A single waiting frame is usually near the tail, after any queued audio.
            // Otherwise remove the oldest frames first, including when the limit drops.
            if videoCount == 1, pending.last?.isVideo == true {
                videoCount = 0
                return [pending.removeLast()]
            }
            var discarded: [Item] = []
            while videoCount >= limit {
                let first = videoCount == 1 ? pending.lastIndex(where: \.isVideo) : pending.firstIndex(where: \.isVideo)
                guard let first else { break }
                discarded.append(pending.remove(at: first))
                videoCount -= 1
            }
            return discarded
        }

        func waitForWork(isolation: isolated (any Actor)? = #isolation) async -> Bool {
            await withCheckedContinuation { continuation in
                lock.withLock {
                    if !pending.isEmpty || closed {
                        continuation.resume(returning: !pending.isEmpty)
                    } else {
                        waiter = continuation
                    }
                }
            }
        }

        func takeBatch(forPreview: Bool = false) -> [Item] {
            lock.withLock {
                // Keep a waiting image replaceable while earlier packets or markers are delivered.
                if forPreview, videoCount > 0, let image = pending.firstIndex(where: \.isVideo), image > 0 {
                    let prefix = Array(pending[..<image])
                    pending.removeFirst(image)
                    return prefix
                }
                defer { pending = []; videoCount = 0 }
                return pending
            }
        }

        func drain<Receiver: Actor>(on receiver: isolated Receiver, _ consume: @Sendable (isolated Receiver, Element) -> Void) {
            drain { consume(receiver, $0) }
        }

        func drain(forPreview: Bool = false, _ consume: (Element) -> Void) {
            var batch = takeBatch(forPreview: forPreview)
            for index in batch.indices {
                guard let value = batch[index].takeValue(), !Task.isCancelled else { continue }
                consume(value)
            }
        }

        func discard() {
            var batch = takeBatch()
            for index in batch.indices { _ = batch[index].takeValue() }
        }

        func close() {
            lock.withLock {
                closed = true
                waiter?.resume(returning: false)
                waiter = nil
            }
        }
    }
}

extension MediaQueue where Element == StreamSample {
    /// Direct images keep their place in the FIFO even when a later mixer
    /// frame replaces an older waiting mixer image.
    package func appendDirect(_ sample: StreamSample) {
        let inbox = lock.withLock { worker?.inbox }
        inbox?.send(.value(sample, video: false), limit: 0)
    }
}

extension MediaQueue where Element == CMSampleBuffer {
    /// Only decoded images can replace one another. Keep compressed samples
    /// and control buffers in order for AVSampleBufferDisplayLayer.
    static func preview() -> MediaQueue {
        let queue = MediaQueue(isVideo: { $0.imageBuffer != nil })
        queue.setVideoLimit(1)
        return queue
    }
}
