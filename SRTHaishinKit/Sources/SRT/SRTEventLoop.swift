import Foundation
import libsrt

/// One blocking worker for all connected sockets. The lock serializes registrations,
/// one-shot waiters and removal, but is never held across epoll_wait.
final class SRTEventLoop: @unchecked Sendable {
    static let shared = SRTEventLoop()

    enum Direction: Sendable {
        case read
        case write

        var mask: Int32 {
            Int32(self == .read ? SRT_EPOLL_IN.rawValue : SRT_EPOLL_OUT.rawValue)
        }
    }

    struct Waiter {
        let id: Token
        let deadline: DispatchTime?
        let continuation: CheckedContinuation<Bool, Never>
    }

    private let lock = NSLock()
    private let worker = DispatchQueue(label: "com.haishinkit.SRTHaishinKit.epoll")
    private var registrations: [SRTSOCKET: Registration] = [:]
    private var poll: Poll?

    private init() {
    }

    func register(_ socket: SRTSOCKET, disconnected: @escaping @Sendable () -> Void) throws -> Registration {
        try lock.withLock {
            let poll = try self.poll ?? Poll()
            var events = Int32(SRT_EPOLL_ERR.rawValue)
            guard registrations[socket] == nil, srt_epoll_add_usock(poll.id, socket, &events) != SRT_ERROR else {
                throw SRTSocket.Error.illegalState("Unable to register SRT socket")
            }
            guard srt_getsockstate(socket) == SRTS_CONNECTED else {
                srt_epoll_remove_usock(poll.id, socket)
                throw SRTSocket.Error.notConnected
            }
            let registration = Registration(socket, disconnected: disconnected)
            registrations[socket] = registration
            if self.poll == nil {
                self.poll = poll
                worker.async { self.run(poll) }
            } else {
                poll.wake()
            }
            return registration
        }
    }

    func remove(_ registration: Registration) {
        change { completions in
            guard registrations[registration.socket] === registration else { return }
            retire(registration, completions: &completions)
        }
    }

    /// False means timeout, cancellation, or teardown. Recheck the operation after readiness.
    func wait(_ direction: Direction, on registration: Registration, until deadline: DispatchTime?) async -> Bool {
        let id = Token()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                change { completions in
                    guard !Task.isCancelled, deadline.map({ $0 > .now() }) ?? true,
                          registrations[registration.socket] === registration,
                          registration.waiters[direction] == nil else {
                        completions.append { continuation.resume(returning: false) }
                        return
                    }
                    registration.waiters[direction] = Waiter(id: id, deadline: deadline, continuation: continuation)
                    update(registration, completions: &completions)
                    // A shorter deadline must interrupt an existing indefinite wait.
                    if deadline != nil { poll?.wake() }
                }
            }
        } onCancel: {
            self.change { completions in
                guard registration.waiters[direction]?.id === id,
                      let waiter = registration.waiters.removeValue(forKey: direction) else { return }
                completions.append { waiter.continuation.resume(returning: false) }
                self.update(registration, completions: &completions)
            }
        }
    }

    // Cancellation handlers can run concurrently with readiness and shutdown.
    // Claim each waiter exactly once, then resume outside the registration lock.
    private func change(_ body: (inout [() -> Void]) -> Void) {
        var completions: [() -> Void] = []
        lock.withLock { body(&completions) }
        for complete in completions { complete() }
    }

    private func retire(_ registration: Registration, completions: inout [() -> Void]) {
        registrations.removeValue(forKey: registration.socket)
        if let poll {
            srt_epoll_remove_usock(poll.id, registration.socket)
        }
        for waiter in registration.waiters.values {
            completions.append { waiter.continuation.resume(returning: false) }
        }
        registration.waiters.removeAll()
        if registrations.isEmpty { poll?.wake() }
    }

    private func update(_ registration: Registration, completions: inout [() -> Void]) {
        guard let poll else { return }
        var events = Int32(SRT_EPOLL_ERR.rawValue)
        for direction in registration.waiters.keys {
            events |= direction.mask
        }
        if srt_epoll_update_usock(poll.id, registration.socket, &events) == SRT_ERROR {
            retire(registration, completions: &completions)
            completions.append(registration.disconnected)
        }
    }

    private func run(_ poll: Poll) {
        while true {
            let (snapshot, deadline) = lock.withLock {
                if registrations.isEmpty { self.poll = nil }
                let earliest = registrations.values.compactMap { registration in
                    registration.waiters.values.compactMap(\.deadline).min()
                }.min()
                return (registrations, earliest)
            }
            guard !snapshot.isEmpty else { return }
            let ready = poll.wait(capacity: snapshot.count, until: deadline)
            change { completions in
                let now = DispatchTime.now()
                for (socket, registration) in snapshot where registrations[socket] === registration {
                    let events = ready?[socket] ?? 0
                    // ERR appears in both arrays. A duplex socket can also be ready in
                    // both directions, so verify its state before treating it as lost.
                    if ready == nil || (events != 0 && srt_getsockstate(socket) != SRTS_CONNECTED) {
                        retire(registration, completions: &completions)
                        completions.append(registration.disconnected)
                        continue
                    }
                    var changed = false
                    for (direction, waiter) in registration.waiters {
                        let available = events & direction.mask != 0
                        if available || waiter.deadline.map({ $0 <= now }) == true {
                            registration.waiters.removeValue(forKey: direction)
                            completions.append { waiter.continuation.resume(returning: available) }
                            changed = true
                        }
                    }
                    if changed { update(registration, completions: &completions) }
                }
            }
        }
    }
}
