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

    /// For consumers that must suspend while processing a value.
    package func start(_ consume: @escaping @Sendable (Element) async -> Void) {
        startWorker { inbox in
            while await inbox.waitForWork() {
                for item in inbox.takeBatch() {
                    switch item {
                    case .value(let value, _):
                        if !Task.isCancelled { await consume(value) }
                    case .barrier(let continuation):
                        continuation.resume()
                    }
                }
            }
        }
    }

    private func startWorker(_ run: @escaping @Sendable (Inbox) async -> Void) {
        lock.withLock {
            guard worker == nil else { return }
            let inbox = Inbox()
            worker = (inbox, Task { await run(inbox) })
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

        var isVideo: Bool {
            if case .value(_, true) = self { return true }
            return false
        }
    }

    private final class Inbox: @unchecked Sendable {
        private let lock = NSLock()
        private var pending: [Item] = []
        private var videoCount = 0
        private var waiter: CheckedContinuation<Bool, Never>?
        private var closed = false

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
                    while limit > 0, videoCount >= limit, let first = pending.firstIndex(where: \.isVideo) {
                        discarded.append(pending.remove(at: first))
                        videoCount -= 1
                    }
                    videoCount += 1
                }
                pending.append(item)
                waiter?.resume(returning: true)
                waiter = nil
            }
        }

        func waitForWork() async -> Bool {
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

        func takeBatch() -> [Item] {
            lock.withLock {
                defer { pending = []; videoCount = 0 }
                return pending
            }
        }

        func drain<Receiver: Actor>(on receiver: isolated Receiver, _ consume: @Sendable (isolated Receiver, Element) -> Void) {
            for item in takeBatch() {
                switch item {
                case .value(let value, _):
                    if !Task.isCancelled { consume(receiver, value) }
                case .barrier(let continuation):
                    continuation.resume()
                }
            }
        }

        func discard() {
            for case .barrier(let continuation) in takeBatch() { continuation.resume() }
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
