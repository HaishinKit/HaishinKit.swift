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

    private var audio: AudioOutput?
    private var video: VideoOutput?

    mutating func audioStream(for codec: AudioCodec) -> AsyncStream<(AVAudioBuffer, AVAudioTime)> {
        let receiver = AudioOutput()
        codec.delegate = receiver
        audio = receiver
        return receiver.output.stream
    }

    mutating func videoStream(for codec: VideoCodec) -> AsyncStream<CMSampleBuffer> {
        let receiver = VideoOutput()
        codec.delegate = receiver
        video = receiver
        return receiver.output.stream
    }

    mutating func finish() {
        audio?.output.continuation.finish()
        video?.output.continuation.finish()
        audio = nil
        video = nil
    }
}
