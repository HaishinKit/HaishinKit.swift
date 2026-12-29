import Accelerate
import CoreMedia
import Foundation

/// Configures video mixing.
public struct VideoMixerSettings: Codable, Sendable {
    /// The default setting for the mixer.
    public static let `default`: VideoMixerSettings = .init()

    /// The type of image rendering mode.
    public enum Mode: String, Codable, Sendable {
        /// The input buffer will be used as it is. No effects will be applied.
        case passthrough
        /// Off-screen rendering will be performed to allow for more flexible drawing.
        case offscreen
    }

    /// Specifies the image rendering mode.
    public var mode: Mode

    /// Freezes the last mixed passthrough frame. If no frame is available after a
    /// reset, track change or restart, mixed video resumes only when unmuted.
    /// Outputs selecting individual sources continue to receive live images.
    public var isMuted: Bool

    /// Specifies the main track number.
    public var mainTrack: UInt8

    /// Create a new instance.
    public init(mode: Mode = .passthrough, isMuted: Bool = false, mainTrack: UInt8 = 0) {
        self.mode = mode
        self.isMuted = isMuted
        self.mainTrack = mainTrack
    }
}
