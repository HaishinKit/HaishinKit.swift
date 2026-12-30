import AVFoundation

/// Receives read-only media in delivery order for each track.
///
/// Callbacks are synchronous. Return promptly and retain buffers as needed.
/// Other outputs can share their storage. Do not mutate or invalidate it.
public protocol MediaMixerOutput: AnyObject, Sendable {
    /// Selected source track, `UInt8.max` for mixed video, or `nil` for no video.
    var videoTrackId: UInt8? { get async }
    /// Only `UInt8.max` delivers mixed audio. Source IDs and `nil` disable delivery.
    var audioTrackId: UInt8? { get async }

    /// Receives a video frame on the mixer timeline.
    /// - Parameters:
    ///   - mixer: The source mixer.
    ///   - sampleBuffer: The selected video frame.
    func mixer(_ mixer: MediaMixer, didOutput sampleBuffer: CMSampleBuffer)

    /// Receives mixed audio.
    /// - Parameters:
    ///   - mixer: The source mixer.
    ///   - buffer: PCM frames with storage independent of the mixer's reusable buffers.
    ///   - when: The time of the first frame.
    func mixer(_ mixer: MediaMixer, didOutput buffer: AVAudioPCMBuffer, when: AVAudioTime)

    /// Changes the track selection for one media type.
    /// - Parameters:
    ///   - id: Use `UInt8.max` for mixed output or `nil` to disable delivery. Source IDs select video only.
    ///   - mediaType: Audio or video.
    func selectTrack(_ id: UInt8?, mediaType: CMFormatDescription.MediaType) async
}

// Built-in outputs share a stable selection object with the mixer. External
// outputs continue to supply their tracks through the public async getters.
package protocol MixerTrackSelectionProviding: Sendable {
    nonisolated var trackSelection: MixerTrackSelection { get }
}

// The output actor serializes changes. Each mixer reads the current selection
// under the same lock and releases it before invoking any output callback.
package final class MixerTrackSelection: @unchecked Sendable {
    private let lock = NSLock()
    private var video: UInt8? = .max
    private var audio: UInt8? = .max

    package var videoTrackId: UInt8? { lock.withLock { video } }
    package var audioTrackId: UInt8? { lock.withLock { audio } }

    package init() {}

    package func selectTrack(_ id: UInt8?, mediaType: CMFormatDescription.MediaType) {
        lock.withLock {
            switch mediaType {
            case .audio:
                audio = id
            case .video:
                video = id
            default:
                break
            }
        }
    }
}
