import libsrt

extension SRTEventLoop {
    // Registration identity distinguishes connections when libsrt reuses a socket handle.
    final class Registration: @unchecked Sendable {
        let socket: SRTSOCKET
        let disconnected: @Sendable () -> Void
        // Only accessed under SRTEventLoop.lock.
        var waiters: [Direction: Waiter] = [:]

        init(_ socket: SRTSOCKET, disconnected: @escaping @Sendable () -> Void) {
            self.socket = socket
            self.disconnected = disconnected
        }
    }
}
