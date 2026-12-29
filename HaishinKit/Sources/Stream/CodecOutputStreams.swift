import AVFoundation

/// Bridges synchronous codec callbacks to the stream actors' long-lived consumers.
/// Each subscription owns its continuation, so late callbacks cannot reach a new run.
struct CodecOutputStreams {
    private final class AudioOutput: AudioCodecDelegate {
        let output = AsyncStream<(AVAudioBuffer, AVAudioTime)>.makeStream()

        func audioCodec(didOutput buffer: AVAudioBuffer, when: AVAudioTime) {
            output.continuation.yield((buffer, when))
        }

        deinit { output.continuation.finish() }
    }

    private final class VideoOutput: VideoCodecDelegate {
        let output = AsyncStream<CMSampleBuffer>.makeStream()

        func videoCodec(didOutput sampleBuffer: CMSampleBuffer) {
            output.continuation.yield(sampleBuffer)
        }

        deinit { output.continuation.finish() }
    }

    // A callback may still retain its receiver when the subscription changes.
    private var audio: AudioOutput? {
        didSet { oldValue?.output.continuation.finish() }
    }
    private var video: VideoOutput? {
        didSet { oldValue?.output.continuation.finish() }
    }

    mutating func audioStream(for codec: AudioCodec) -> AsyncStream<(AVAudioBuffer, AVAudioTime)> {
        let receiver = AudioOutput()
        audio = receiver
        codec.delegate = receiver
        return receiver.output.stream
    }

    mutating func videoStream(for codec: VideoCodec) -> AsyncStream<CMSampleBuffer> {
        let receiver = VideoOutput()
        video = receiver
        codec.delegate = receiver
        return receiver.output.stream
    }

    mutating func finish() {
        audio = nil
        video = nil
    }
}
