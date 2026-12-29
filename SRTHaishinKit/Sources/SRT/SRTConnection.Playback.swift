import Foundation

extension SRTConnection {
    // The stream retains this single-reader reservation until its read task has stopped.
    final class Playback: Sendable {
        let inputs: AsyncStream<Data>

        init(_ socket: SRTSocket) {
            inputs = socket.inputs
        }
    }
}
