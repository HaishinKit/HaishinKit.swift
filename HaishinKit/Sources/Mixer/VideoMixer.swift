import CoreMedia
import Foundation

/// Serializes captured and manually appended video with configuration changes.
final class VideoMixer {
    struct Frame: Sendable {
        let modeGeneration: UInt64
        let track: UInt8
        let isMainTrack: Bool
        let isOffscreen: Bool
        let input: CMSampleBuffer
        let output: CMSampleBuffer?
    }

    let queue = DispatchQueue(label: "com.haishinkit.HaishinKit.VideoCaptureUnit.lock")

    var settings: VideoMixerSettings { queue.sync { configuration } }
    var inputFormats: [UInt8: CMFormatDescription] { queue.sync { formats } }

    private var configuration = VideoMixerSettings.default
    private var modeGeneration: UInt64 = 0
    private var formats: [UInt8: CMFormatDescription] = [:]
    private var lastFrame: CMSampleBuffer?
    private var output: MediaQueue<Frame>?

    @discardableResult
    func setSettings(_ settings: VideoMixerSettings) -> UInt64 {
        queue.sync {
            if configuration.mainTrack != settings.mainTrack || configuration.mode != settings.mode {
                lastFrame = nil
            }
            if configuration.mode != settings.mode { modeGeneration &+= 1 }
            configuration = settings
            return modeGeneration
        }
    }

    func start(_ consume: @escaping @Sendable (Frame) async -> Void) {
        queue.sync {
            guard output == nil else { return }
            let output = MediaQueue<Frame>()
            output.start(consume)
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
        queue.sync { capture(track, sampleBuffer: buffer) }
    }

    func capture(_ track: UInt8, sampleBuffer: CMSampleBuffer) {
        dispatchPrecondition(condition: .onQueue(queue))
        guard let output, sampleBuffer.isValid else { return }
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
                            isOffscreen: offscreen, input: sampleBuffer, output: mixed))
    }
}
