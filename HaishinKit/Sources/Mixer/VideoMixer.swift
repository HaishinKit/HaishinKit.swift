import CoreMedia
import Foundation

/// The capture delegate runs on this queue. Manual input, configuration and
/// lifecycle changes join the same queue before accessing mutable state.
final class VideoMixer: @unchecked Sendable {
    struct Frame: Sendable {
        let modeGeneration: UInt64
        let track: UInt8
        let isMainTrack: Bool
        let isOffscreen: Bool
        // Only the AVCapture delegate supplies an arrival time. A manual
        // append may have identical timestamps and even use the same queue.
        let cameraArrival: TimeInterval?
        let input: CMSampleBuffer
        let output: CMSampleBuffer?
    }

    let queue = DispatchQueue(label: "com.haishinkit.HaishinKit.VideoCaptureUnit.lock")
    private let queueKey = DispatchSpecificKey<Void>()

    var settings: VideoMixerSettings { queue.sync { configuration } }
    var inputFormats: [UInt8: CMFormatDescription] { queue.sync { formats } }

    private var configuration = VideoMixerSettings.default
    private var modeGeneration: UInt64 = 0
    private var formats: [UInt8: CMFormatDescription] = [:]
    private var lastFrame: CMSampleBuffer?
    private var output: MediaQueue<Frame>?

    init() {
        queue.setSpecific(key: queueKey, value: ())
    }

    @discardableResult
    func setSettings(_ settings: VideoMixerSettings) -> UInt64 {
        queue.sync {
            // Releasing an image can synchronously submit another frame on this queue.
            let previous = lastFrame
            defer { withExtendedLifetime(previous) {} }
            if configuration.mainTrack != settings.mainTrack || configuration.mode != settings.mode {
                lastFrame = nil
            }
            if configuration.mode != settings.mode { modeGeneration &+= 1 }
            configuration = settings
            return modeGeneration
        }
    }

    func start(_ configure: (MediaQueue<Frame>) -> Void) {
        queue.sync {
            guard output == nil else { return }
            let output = MediaQueue<Frame>()
            configure(output)
            self.output = output
        }
    }

    func finish() {
        queue.sync {
            output?.cancel()
            output = nil
            lastFrame = nil
            formats.removeAll()
        }
    }

    func reset(_ track: UInt8) {
        queue.sync {
            formats[track] = nil
            if configuration.mainTrack == track { lastFrame = nil }
        }
    }

    func append(_ track: UInt8, buffer: CMSampleBuffer) {
        if DispatchQueue.getSpecific(key: queueKey) != nil {
            capture(track, sampleBuffer: buffer)
        } else {
            queue.sync { capture(track, sampleBuffer: buffer) }
        }
    }

    func capture(_ track: UInt8, sampleBuffer: CMSampleBuffer, cameraArrival: TimeInterval? = nil) {
        dispatchPrecondition(condition: .onQueue(queue))
        guard let output, sampleBuffer.isValid else { return }
        // Publish this frame before a release callback can enqueue its successor.
        let previous = lastFrame
        defer { withExtendedLifetime(previous) {} }
        formats[track] = sampleBuffer.formatDescription
        let main = configuration.mainTrack == track
        let offscreen = configuration.mode == .offscreen
        var mixed: CMSampleBuffer?
        if main && !offscreen {
            if !configuration.isMuted {
                lastFrame = sampleBuffer
                mixed = sampleBuffer
            } else if let lastFrame {
                // Freeze the last visible image without writing to either source.
                mixed = try? CMSampleBuffer(copying: lastFrame, withNewTiming: [sampleBuffer.sampleTimingInfo(at: 0)])
            }
        }
        output.append(Frame(modeGeneration: modeGeneration, track: track, isMainTrack: main,
                            isOffscreen: offscreen, cameraArrival: cameraArrival, input: sampleBuffer, output: mixed))
    }
}
