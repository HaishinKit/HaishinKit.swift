import AVFoundation
import Foundation

/// An object that provides a stream ingest feature.
package final class OutgoingStream {
    package private(set) var isRunning = false

    /// Specifies the audio compression properties.
    package var audioSettings: AudioCodecSettings {
        get {
            audioCodec.settings
        }
        set {
            audioCodec.settings = newValue
        }
    }

    /// The audio input format.
    package private(set) var audioInputFormat: CMFormatDescription?

    /// Specifies the video compression properties.
    package var videoSettings: VideoCodecSettings {
        get {
            videoCodec.settings
        }
    }

    /// Atomic compressed-output counters for the active common video encoding context.
    /// Nil indicates no active measurement; counters stop before muxing and transport submission.
    package var videoEncodingStatistics: VideoCodecOutputStatistics? { videoCodec.encodingStatistics }

    package func setVideoSettings(_ settings: VideoCodecSettings) throws { try videoCodec.configure(settings) }

    /// The video input format.
    package private(set) var videoInputFormat: CMFormatDescription?

    private var audioCodec = AudioCodec()
    private var videoCodec = VideoCodec()
    private var delivery: CodecDelivery?
    private var encodingSampler = EncodingStatisticsSampler()

    package func getEncodingStatistics(resetInterval: Bool) -> StreamEncodingStatistics {
        let video = videoEncodingStatistics.map {
            EncodedMediaStatistics(generation: $0.generation, totalBytes: $0.totalBytes, totalOutputBuffers: $0.totalOutputBuffers)
        }
        let now = streamMonotonicTime()
        return .init(
            configuredVideoBitrate: videoSettings.bitRate,
            configuredAudioBitrate: audioSettings.bitRate,
            encoderVideoTargetBitrate: videoSettings.bitRate,
            audio: encodingSampler.sample("audio", value: audioCodec.encodingCounter.snapshot, reset: resetInterval, time: now),
            video: encodingSampler.sample("video", value: video, reset: resetInterval, time: now)
        )
    }

    /// Create a new instance.
    package init() {
    }

    /// Appends a sample buffer for publish.
    package func append(_ sampleBuffer: CMSampleBuffer) {
        switch sampleBuffer.formatDescription?.mediaType {
        case .audio:
            audioInputFormat = sampleBuffer.formatDescription
            audioCodec.append(sampleBuffer)
        case .video:
            videoInputFormat = sampleBuffer.formatDescription
            videoCodec.append(sampleBuffer)
        default:
            break
        }
    }

    /// Appends a sample buffer for publish.
    package func append(_ audioBuffer: AVAudioBuffer, when: AVAudioTime) {
        audioInputFormat = audioBuffer.format.formatDescription
        audioCodec.append(audioBuffer, when: when)
    }

    func startRunning<Receiver: Actor>(on receiver: Receiver, _ consume: @escaping @Sendable (isolated Receiver, StreamSample) -> Void) {
        start { $0.startBatched(on: receiver, consume) }
    }

    package func startRunning(_ consume: @escaping @Sendable (StreamSample) async -> Void) {
        start { $0.start(consume) }
    }

    private func start(_ configure: (MediaQueue<StreamSample>) -> Void) {
        guard !isRunning else { return }
        let delivery = CodecDelivery()
        configure(delivery.queue)
        self.delivery = delivery
        videoCodec.delegate = delivery
        audioCodec.delegate = delivery
        videoCodec.startRunning()
        audioCodec.startRunning()
        isRunning = true
    }

    /// Wait for packets already emitted by the codecs, without forcing a native drain.
    package func flush(isolation: isolated (any Actor)? = #isolation) async {
        await delivery?.queue.flush()
    }

    package func stopRunning() {
        guard isRunning else { return }
        isRunning = false
        videoCodec.stopRunning()
        audioCodec.stopRunning()
        videoCodec.delegate = nil
        audioCodec.delegate = nil
        delivery?.queue.cancel()
        delivery = nil
    }
}
