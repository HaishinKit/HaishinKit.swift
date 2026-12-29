import Darwin
import Dispatch
import libsrt

extension SRTEventLoop {
    // A system socket can interrupt srt_epoll_wait for shutdown or an earlier timeout.
    // The poll descriptor and wake pair live only while the loop has registrations.
    final class Poll: Sendable {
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
}
