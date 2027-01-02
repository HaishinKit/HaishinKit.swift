import AVFAudio
import AVFoundation
import CoreImage
import CoreMedia

/// A media stream that accepts direct input and mixer callbacks.
public protocol StreamConvertible: Actor, MediaMixerOutput {
    /// The current state of the stream.
    var readyState: StreamReadyState { get }
    /// The sound transform value control.
    var soundTransform: SoundTransform? { get async }
    /// The audio compression properties.
    var audioSettings: AudioCodecSettings { get }
    /// The video compression properties.
    var videoSettings: VideoCodecSettings { get }

    /// Sets the bitrate strategy object.
    func setBitRateStrategy(_ bitRateStrategy: (some StreamBitRateStrategy)?)

    /// Sets the audio compression properties.
    func setAudioSettings(_ audioSettings: AudioCodecSettings) throws

    /// Sets the video compression properties.
    func setVideoSettings(_ videoSettings: VideoCodecSettings) throws

    /// Sets the sound transform value control.
    func setSoundTransform(_ soundTransfrom: SoundTransform) async

    /// Limits the number of uncompressed video frames waiting for this stream to process mixer input.
    ///
    /// The stream drops older waiting images before encoding and notifying its outputs.
    /// Previews and recorders attached to the stream therefore miss those images.
    /// Outputs attached directly to the mixer have independent delivery.
    /// Direct calls to `append` bypass this limit. Audio and compressed packets are never counted.
    /// - Parameter videoInputBufferCounts: A positive value keeps the newest waiting images
    ///   as new images arrive. A nonpositive value disables the limit.
    func setVideoInputBufferCounts(_ videoInputBufferCounts: Int)

    /// Submits a sample synchronously for asynchronous processing by the stream.
    ///
    /// Call directly from one ordered producer per track. Direct input shares the
    /// mixer input queue and bypasses its video limit. For concurrent callers,
    /// queue admission determines order. Supported media types depend on the stream.
    /// - Parameter sampleBuffer: An owned sample. Keep it and its backing storage
    ///   read-only while the stream or an output retains them.
    nonisolated func append(_ sampleBuffer: CMSampleBuffer)

    /// Submits audio to the same FIFO as video and mixer callbacks.
    ///
    /// Call directly in timestamp order. Processing can continue after this call
    /// returns. Copy storage that a capture callback or encoder will reuse.
    /// - Parameters:
    ///   - audioBuffer: Owned PCM or compressed audio. Keep its data and packet
    ///     descriptions read-only while retained by the stream or its outputs.
    ///   - when: The time of the first audio frame.
    nonisolated func append(_ audioBuffer: AVAudioBuffer, when: AVAudioTime)

    /// Waits for earlier direct and mixer input in the current queue to reach
    /// the stream's processing step, including synchronous output callbacks.
    ///
    /// Stop submitting input and await this method before closing the stream,
    /// changing direction or removing an output that needs the last samples.
    /// It does not wait for a detached queue. Cancelling the queue can discard
    /// pending input and release waiters. Encoding, network delivery, recording
    /// and the lifetime of retained buffers can extend past this call.
    func flushInput() async

    /// Attaches an audio player instance for playback.
    func attachAudioPlayer(_ audioPlayer: AudioPlayer?) async

    /// Adds an output observer.
    func addOutput(_ obserber: some StreamOutput)

    /// Removes an output observer.
    func removeOutput(_ observer: some StreamOutput)

    /// Dispatch a network monitor event.
    func dispatch(_ event: NetworkMonitorEvent) async
}

/// Optional encoder statistics, preserving existing StreamConvertible requirements.
public protocol StreamEncodingStatisticsProvider: Actor {
    /// Samples the active encoder generations.
    /// - Parameter resetInterval: Start a new measurement interval after this read.
    /// - Returns: A fresh snapshot, or nil if unavailable.
    func encodingStatistics(resetInterval: Bool) async -> StreamEncodingStatistics?
}

extension StreamConvertible {
    /// Samples compressed output before transport. Custom streams may omit this capability.
    /// - Parameter resetInterval: Start a new measurement interval after this read.
    /// - Returns: A fresh snapshot, or nil if unavailable.
    public func getEncodingStatistics(resetInterval: Bool) async -> StreamEncodingStatistics? {
        await (self as? any StreamEncodingStatisticsProvider)?.encodingStatistics(resetInterval: resetInterval)
    }
}

package protocol _Stream: StreamConvertible, StreamEncodingStatisticsProvider {
    nonisolated var input: MediaQueue<StreamSample> { get }
    func process(_ sampleBuffer: CMSampleBuffer)
    func process(_ audioBuffer: AVAudioBuffer, when: AVAudioTime)
    func didReceive(_ buffer: CMSampleBuffer)
    func didReceive(_ buffer: AVAudioBuffer, when: AVAudioTime)
    var incoming: IncomingStream { get }
    var outgoing: OutgoingStream { get }
    var outputs: [any StreamOutput] { get set }
    var bitRateStrategy: (any StreamBitRateStrategy)? { get set }
}

extension _Stream {
    /// Samples the stream's current encoders.
    /// - Parameter resetInterval: Start a new measurement interval after this read.
    /// - Returns: A fresh snapshot, or nil if unavailable.
    public func encodingStatistics(resetInterval: Bool) -> StreamEncodingStatistics? {
        outgoing.getEncodingStatistics(resetInterval: resetInterval)
    }

    /// Waits for earlier input in the current queue, including synchronous output callbacks.
    ///
    /// Stop submitting and await this method before closing, changing direction or
    /// removing an output. It does not wait for a detached queue. Cancellation can
    /// discard pending input. Encoding, network delivery, recording and buffer
    /// retention can continue after the wait.
    public func flushInput() async {
        await input.flush()
    }

    package nonisolated func startInput() {
        input.startBatched(on: self) { stream, sample in
            stream.process(sample)
        }
    }

    package func startEncoding() {
        outgoing.startRunning(on: self) { stream, sample in
            stream.process(sample)
        }
    }

    // The input consumer and codec callbacks already run on this actor.
    // Process them here so a close can finish input before draining codec output.
    private func process(_ sample: StreamSample) {
        switch sample {
        case .video(let video):
            process(video)
        case .audio(let audio, let when):
            process(audio, when: when)
        }
    }

    package func didReceive(_ buffer: CMSampleBuffer) {
        guard !Task.isCancelled else { return }
        process(buffer)
    }

    package func didReceive(_ buffer: AVAudioBuffer, when: AVAudioTime) {
        guard !Task.isCancelled else { return }
        process(buffer, when: when)
    }

    public var soundTransform: SoundTransform? {
        get async {
            await incoming.soundTransfrom
        }
    }

    public var audioSettings: AudioCodecSettings {
        outgoing.audioSettings
    }

    public var videoSettings: VideoCodecSettings {
        outgoing.videoSettings
    }

    public func setBitRateStrategy(_ bitRateStrategy: (some StreamBitRateStrategy)?) {
        self.bitRateStrategy = bitRateStrategy
    }

    public func setVideoInputBufferCounts(_ videoInputBufferCounts: Int) {
        input.setVideoLimit(videoInputBufferCounts)
    }

    public func setSoundTransform(_ soundTransform: SoundTransform) async {
        await incoming.setSoundTransform(soundTransform)
    }

    public func attachAudioPlayer(_ audioPlayer: AudioPlayer?) async {
        await incoming.attachAudioPlayer(audioPlayer)
    }

    public func addOutput(_ observer: some StreamOutput) {
        guard !outputs.contains(where: { $0 === observer }) else {
            return
        }
        outputs.append(observer)
    }

    public func removeOutput(_ observer: some StreamOutput) {
        if let index = outputs.firstIndex(where: { $0 === observer }) {
            outputs.remove(at: index)
        }
    }
}
