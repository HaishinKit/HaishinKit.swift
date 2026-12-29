import Foundation

/// The current state of a stream's playback or publishing operation.
public enum StreamReadyState: Int, Sendable {
    /// The stream is idle.
    case idle
    /// Playback is starting. RTMP awaits server approval while SRT reserves the connection's input.
    case play
    /// The stream is playing.
    case playing
    /// Publishing is starting. RTMP awaits server approval while SRT checks the connection locally.
    case publish
    /// The stream is publishing.
    case publishing
}
