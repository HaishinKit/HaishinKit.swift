import libsrt
import Logboard

/// The state of an SRT socket or connection.
///
/// Raw values correspond to the SRT library's socket states. See
/// ``SRTConnection/status`` for the transitions reported by a connection.
public enum SRTSocketStatus: Int, Sendable {
    /// The socket state is unavailable.
    case unknown = 0
    /// The socket has been created.
    case `init` = 1
    /// The socket is bound to a local address.
    case opened = 2
    /// The listener is ready to accept a peer.
    case listening = 3
    /// A connection attempt is in progress.
    case connecting = 4
    /// The connection is ready to send and receive data.
    case connected = 5
    /// A transport or I/O failure has interrupted the connection.
    case broken = 6
    /// The connection is shutting down.
    case closing = 7
    /// No connection is active. A new connection attempt can begin.
    case closed = 8
    /// The socket handle no longer exists.
    case nonexist = 9

    init?(_ status: SRT_SOCKSTATUS) {
        self.init(rawValue: Int(status.rawValue))
        logger.trace(self)
    }
}
