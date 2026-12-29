import Darwin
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

    // A registration, rather than just the reusable native handle, identifies a connection.
    final class Registration: @unchecked Sendable {
        fileprivate let socket: SRTSOCKET
        fileprivate let disconnected: @Sendable () -> Void
        // Only accessed under SRTEventLoop.lock.
        fileprivate var waiters: [Direction: Waiter] = [:]

        fileprivate init(_ socket: SRTSOCKET, disconnected: @escaping @Sendable () -> Void) {
            self.socket = socket
            self.disconnected = disconnected
        }
    }

    fileprivate final class Token: Sendable {}

    fileprivate struct Waiter {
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

    // Cancellation handlers can run concurrently with readiness and shutdown.
    // Claim each waiter exactly once, then resume outside the registration lock.
    private func change(_ body: (inout [() -> Void]) -> Void) {
        var completions: [() -> Void] = []
        lock.withLock { body(&completions) }
        for complete in completions { complete() }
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

// A system socket can interrupt srt_epoll_wait for shutdown or an earlier timeout.
// The poll descriptor and wake pair live only while the loop has registrations.
private final class Poll: Sendable {
    let id: Int32
    private let reader: Int32
    private let writer: Int32

    init() throws {
        var pair: [Int32] = [-1, -1]
        guard socketpair(AF_UNIX, SOCK_STREAM, 0, &pair) == 0 else {
            throw SRTSocket.Error.illegalState("Unable to create SRT wake sockets")
        }
        let reader = pair[0]
        let writer = pair[1]
        let id = srt_epoll_create()
        var events = Int32(SRT_EPOLL_IN.rawValue | SRT_EPOLL_ERR.rawValue)
        guard id >= 0, pair.allSatisfy({ fcntl($0, F_SETFL, O_NONBLOCK) != -1 && fcntl($0, F_SETFD, FD_CLOEXEC) != -1 }),
              srt_epoll_add_ssock(id, reader, &events) != SRT_ERROR else {
            if id >= 0 { srt_epoll_release(id) }
            Darwin.close(reader)
            Darwin.close(writer)
            throw SRTSocket.Error.illegalState("Unable to configure SRT epoll")
        }
        // Transfer ownership only after setup succeeds. A fully initialized Swift
        // instance also runs deinit when its initializer throws.
        self.reader = reader
        self.writer = writer
        self.id = id
        // The worker may still be waking up after the last connection is released.
        srt_startup()
    }

    deinit {
        srt_epoll_release(id)
        Darwin.close(reader)
        Darwin.close(writer)
        srt_cleanup()
    }

    func wake() {
        var byte: UInt8 = 1
        // A full socket is already readable.
        while Darwin.write(writer, &byte, 1) < 0 && errno == EINTR {}
    }

    func wait(capacity: Int, until deadline: DispatchTime?) -> [SRTSOCKET: Int32]? {
        var timeout: Int64 = -1
        if let deadline {
            let now = DispatchTime.now().uptimeNanoseconds
            timeout = deadline.uptimeNanoseconds > now ? Int64((deadline.uptimeNanoseconds - now + 999_999) / 1_000_000) : 0
        }
        var readable = [SRTSOCKET](repeating: SRT_INVALID_SOCK, count: capacity)
        var writable = readable
        var readCount = Int32(capacity)
        var writeCount = readCount
        var systemCount: Int32 = 1
        var systemSocket: Int32 = -1
        let result = srt_epoll_wait(id, &readable, &readCount, &writable, &writeCount, timeout, &systemSocket, &systemCount, nil, nil)
        guard result != SRT_ERROR else {
            return srt_getlasterror(nil) == SRT_ETIMEOUT.rawValue ? [:] : nil
        }
        if systemCount > 0 {
            var bytes = [UInt8](repeating: 0, count: 128)
            while Darwin.read(reader, &bytes, bytes.count) > 0 {}
        }
        var events: [SRTSOCKET: Int32] = [:]
        for socket in readable.prefix(Int(readCount)) {
            events[socket, default: 0] |= Int32(SRT_EPOLL_IN.rawValue)
        }
        for socket in writable.prefix(Int(writeCount)) {
            events[socket, default: 0] |= Int32(SRT_EPOLL_OUT.rawValue)
        }
        return events
    }
}
