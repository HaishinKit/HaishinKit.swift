import AVFAudio
import AVFoundation
import CoreImage
import CoreMedia

/// The interface is the foundation of the RTMPStream and SRTStream.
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

    /// Appends a CMSampleBuffer.
    /// - Parameters:
    ///   - sampleBuffer:The sample buffer to append.
    func append(_ sampleBuffer: CMSampleBuffer)

    /// Appends an AVAudioBuffer.
    /// - Parameters:
    ///   - audioBuffer:The audio buffer to append.
    ///   - when: The audio time to append.
    func append(_ audioBuffer: AVAudioBuffer, when: AVAudioTime)

    /// Attaches an audio player instance for playback.
    func attachAudioPlayer(_ audioPlayer: AudioPlayer?) async

    /// Adds an output observer.
    func addOutput(_ obserber: some StreamOutput)

    /// Removes an output observer.
    func removeOutput(_ observer: some StreamOutput)

    /// Dispatch a network monitor event.
    func dispatch(_ event: NetworkMonitorEvent) async
}

package protocol _Stream: StreamConvertible {
    nonisolated var input: MediaQueue<StreamSample> { get }
    func didReceive(_ buffer: CMSampleBuffer)
    func didReceive(_ buffer: AVAudioBuffer, when: AVAudioTime)
    var incoming: IncomingStream { get }
    var outgoing: OutgoingStream { get }
    var outputs: [any StreamOutput] { get set }
    var bitRateStrategy: (any StreamBitRateStrategy)? { get set }
}

extension _Stream {
    package nonisolated func startInput() {
        input.start(on: self) { stream, sample in
            stream.process(sample)
        }
    }

    package func startEncoding() {
        outgoing.startRunning(on: self) { stream, sample in
            stream.process(sample)
        }
    }

    private func process(_ sample: StreamSample) {
        switch sample {
        case .video(let video):
            append(video)
        case .audio(let audio, let when):
            append(audio, when: when)
        }
    }

    package func didReceive(_ buffer: CMSampleBuffer) {
        guard !Task.isCancelled else { return }
        append(buffer)
    }

    package func didReceive(_ buffer: AVAudioBuffer, when: AVAudioTime) {
        guard !Task.isCancelled else { return }
        append(buffer, when: when)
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
