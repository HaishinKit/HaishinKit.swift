import AVFoundation

/// Receives read-only media in delivery order for each track.
///
/// Callbacks are synchronous. Offscreen video is delivered on the rendering
/// task and may overlap audio delivery. Return promptly and retain buffers as needed.
/// Other outputs can share their storage. Do not mutate or invalidate it.
///
/// The mixer reads the selected track synchronously before each delivery.
/// When migrating an actor or a main-actor view from an asynchronous getter,
/// use a `nonisolated let` for a fixed selection. For a mutable selection,
/// expose a `nonisolated` getter backed by thread-safe storage and update it
/// from ``selectTrack(_:mediaType:)``. Keep reads short and avoid waiting on
/// the output's executor.
public protocol MediaMixerOutput: AnyObject, Sendable {
    /// Selected source track, `UInt8.max` for mixed video, or `nil` for no video.
    nonisolated var videoTrackId: UInt8? { get }
    /// Only `UInt8.max` delivers mixed audio. Source IDs and `nil` disable delivery.
    nonisolated var audioTrackId: UInt8? { get }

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

// The lock protects the list and each registration's lifetime. A new
// registration of the same output must not receive a frame already in flight.
final class RenderOutputs: @unchecked Sendable {
    final class Registration {
        fileprivate let output: any MediaMixerOutput
        fileprivate var active = true

        fileprivate init(_ output: any MediaMixerOutput) {
            self.output = output
        }
    }

    private let lock = NSLock()
    private var registrations: [Registration] = []

    func add(_ output: any MediaMixerOutput) {
        lock.withLock { registrations.append(Registration(output)) }
    }

    func remove(_ output: any MediaMixerOutput) {
        lock.withLock {
            guard let index = registrations.firstIndex(where: { $0.output === output }) else { return }
            registrations.remove(at: index).active = false
        }
    }

    func snapshot() -> [Registration] {
        lock.withLock { registrations }
    }

    func forEachSelected(in snapshot: [Registration], _ deliver: (any MediaMixerOutput) -> Void) {
        for entry in snapshot {
            guard !Task.isCancelled else { return }
            // Both the getter and the callback can run application code.
            guard lock.withLock({ entry.active }), entry.output.videoTrackId == .max,
                  lock.withLock({ entry.active }), !Task.isCancelled else { continue }
            deliver(entry.output)
        }
    }
}

// The lock protects both IDs. Reads release it before output callbacks run.
package final class MixerTrackSelection: @unchecked Sendable {
    private let lock = NSLock()
    private var video: UInt8? = .max
    private var audio: UInt8?

    package var videoTrackId: UInt8? { lock.withLock { video } }
    package var audioTrackId: UInt8? { lock.withLock { audio } }

    package init(audioTrackId: UInt8? = .max) {
        audio = audioTrackId
    }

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
