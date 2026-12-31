import AVFoundation
import HaishinKit
import libdatachannel

/// Encodes outgoing media and processes incoming media for a WebRTC stream.
///
/// Use `RTCPeerConnection` to associate media tracks with the stream. Outgoing
/// audio uses Opus; video supports H.264 and registered VP8/VP9 codec strategies.
public actor RTCStream {
    enum Error: Swift.Error {
        case unsupportedCodec
        case remoteVideoLimitExceeded(String)
    }

    static let supportedAudioCodecs: [AudioCodecSettings.Format] = [.opus]
    static let supportedVideoCodecs: [VideoCodecSettings.Format] = [.h264]

    let id: String = UUID().uuidString
    private(set) var tracks: [RTCMediaTrack] = []
    /// The readiness state reported by the stream.
    public private(set) var readyState: StreamReadyState = .idle
    /// The current video source ID, `UInt8.max` for mixed video, or `nil` for no video.
    /// The selection can be read synchronously from any executor.
    nonisolated public var videoTrackId: UInt8? { trackSelection.videoTrackId }
    /// The current audio selection, readable synchronously from any executor.
    /// Only `UInt8.max` delivers mixed audio. Source IDs and `nil` disable delivery.
    nonisolated public var audioTrackId: UInt8? { trackSelection.audioTrackId }
    private nonisolated let trackSelection = MixerTrackSelection()
    package nonisolated let input = MediaQueue<StreamSample>(isVideo: { $0.isImage })
    package lazy var incoming = IncomingStream(self)
    package lazy var outgoing: OutgoingStream = {
        var stream = OutgoingStream()
        stream.audioSettings = .init(channelMap: [0, 0], format: .opus)
        return stream
    }()
    package var outputs: [any StreamOutput] = []
    package var bitRateStrategy: (any StreamBitRateStrategy)?
    private var direction: RTCDirection = .inactive
    nonisolated let videoSendState = RTCVideoSendState()
    private var negotiatedVideoCodec: VideoCodecType?
    private nonisolated let received = MediaQueue<StreamSample>()
    private let packets = MediaQueue<StreamSample>()

    /// Creates a WebRTC media stream with default encoding settings.
    public init() {
        startInput()
    }

    /// Starts sending, receiving, or both. Inactive/unknown stops both pipelines.
    /// Reapplying a direction does not create additional encoder consumers.
    /// Starting or stopping the sender discards pending direct and mixer input.
    /// Changing between two sending directions preserves queued media.
    /// To finish processing preview input first, stop submitting and await
    /// `flushInput()`. This does not wait for encoding or network delivery.
    /// - Parameter direction: Media flow relative to the local peer.
    public func setDirection(_ direction: RTCDirection) async {
        self.direction = direction
        switch direction {
        case .sendonly, .sendrecv:
            negotiatedVideoCodec = negotiatedVideoCodec ?? effectiveVideoCodec(outgoing.videoSettings)
            startSending()
        default:
            stopSending()
        }
        switch direction {
        case .recvonly, .sendrecv:
            await incoming.startRunning()
            guard self.direction == direction else { return }
            received.start(on: incoming) { incoming, sample in
                switch sample {
                case .video(let buffer): incoming.append(buffer)
                case .audio(let buffer, let when): incoming.append(buffer, when: when)
                }
            }
        default:
            received.cancel()
            await incoming.stopRunning()
        }
    }

    /// Removes associated tracks, discards pending input and stops both media pipelines.
    /// This method does not close the peer connection.
    public func close() async {
        if !outgoing.isRunning { restartInput() }
        await setDirection(.inactive)
        for track in tracks {
            await track.detach(from: self)
        }
        negotiatedVideoCodec = nil
    }

    private func startSending() {
        guard !outgoing.isRunning else { return }
        restartInput()
        packets.start { [weak self, runID = UUID()] sample in
            await self?.send(sample, runID: runID)
        }
        startEncoding()
    }

    private func stopSending() {
        guard outgoing.isRunning else { return }
        restartInput()
        outgoing.stopRunning()
        packets.cancel()
    }

    private func restartInput() {
        input.cancel()
        startInput()
    }

    private func send(_ sample: StreamSample, runID: UUID) async {
        for track in tracks {
            guard !Task.isCancelled else { return }
            switch sample {
            case .video(let video):
                await track.send(video, from: self, runID: runID)
            case .audio(let audio, let when):
                if let packet = audio as? AVAudioCompressedBuffer {
                    await track.send(packet, when: when, from: self)
                }
            }
        }
    }

    func addTrack(_ track: RTCMediaTrack) {
        tracks.append(track)
    }

    func removeTrack(_ track: RTCMediaTrack) {
        tracks.removeAll { $0 === track }
    }

    // Capture codec and settings in one actor turn, before WHIP creates its offer.
    func videoSettingsForNegotiation() -> VideoCodecSettings {
        let settings = outgoing.videoSettings
        negotiatedVideoCodec = effectiveVideoCodec(settings)
        return settings
    }

    private func effectiveVideoCodec(_ settings: VideoCodecSettings) -> VideoCodecType {
        settings.codec ?? (settings.format == .hevc ? .hevc : .h264)
    }
}

extension RTCStream: _Stream {
    // Decoded remote media is playback output, never microphone/camera input.
    // Feeding it back through append would encode and send it to the peer again.
    package func didReceive(_ buffer: CMSampleBuffer) {
        guard !Task.isCancelled else { return }
        outputs.forEach { $0.stream(self, didOutput: buffer) }
    }

    package func didReceive(_ buffer: AVAudioBuffer, when: AVAudioTime) {
        guard !Task.isCancelled else { return }
        outputs.forEach { $0.stream(self, didOutput: buffer, when: when) }
    }

    /// Sets the outgoing audio encoding settings.
    ///
    /// - Parameter audioSettings: Settings that select Opus encoding.
    /// - Throws: An error if the selected format is not Opus.
    public func setAudioSettings(_ audioSettings: AudioCodecSettings) throws {
        guard Self.supportedAudioCodecs.contains(audioSettings.format) else {
            throw Error.unsupportedCodec
        }
        outgoing.audioSettings = audioSettings
    }

    /// Applies video settings after validating RTC's publishing formats and codec strategy setup.
    /// - Parameter videoSettings: Replacement settings; select `.vp8` or `.vp9` with a registered codec factory, or H.264.
    /// - Throws: `Error.unsupportedCodec` for a transport-incompatible selection or
    ///   changing a negotiated codec, or a registered factory's setup/update error.
    /// VP8/VP9 settings exceeding an applied peer's `max-fs` or `max-fr` throw
    /// without replacing the current settings. `expectedFrameRate` defaults to 30;
    /// it is a caller-supplied encoding hint, not input-rate measurement.
    /// Register VPXHaishinKit's factory before selecting VP8/VP9. VP9 uses 8-bit profile 0.
    /// Select the codec before connecting or creating manual peer tracks. Once WHIP
    /// negotiation or sending begins, changing codecs requires closing the stream
    /// and creating matching tracks again. Same-codec controls remain configurable.
    public func setVideoSettings(_ videoSettings: VideoCodecSettings) throws {
        if let codec = videoSettings.codec, !Set<VideoCodecType>([.h264, .vp8, .vp9]).contains(codec) {
            throw Error.unsupportedCodec
        }
        guard Self.supportedVideoCodecs.contains(videoSettings.format) else {
            throw Error.unsupportedCodec
        }
        if let negotiatedVideoCodec, effectiveVideoCodec(videoSettings) != negotiatedVideoCodec {
            throw Error.unsupportedCodec
        }
        try videoSendState.apply(videoSettings) {
            try outgoing.setVideoSettings(videoSettings)
        }
    }

    /// Queues an audio or video sample for the stream to process asynchronously.
    ///
    /// Submit samples in order from a synchronous producer. Direct input shares
    /// the mixer FIFO and bypasses the mixer video limit.
    /// While sending, the stream encodes raw video and forwards compressed video
    /// to associated tracks. Compressed audio goes to incoming media processing.
    /// Use ``append(_:when:)`` to send PCM audio.
    /// Raw video also reaches stream outputs. Supply one VP9 frame per sample.
    /// The stream discards multi-frame superframes.
    /// For VP8/VP9 publishing, supply input at the configured `expectedFrameRate`
    /// (30 fps when nil). Remote frame-rate limits validate only this hint.
    ///
    /// - Parameter sampleBuffer: A sample buffer. Keep the sample and its backing
    ///   storage read-only while the stream or its outputs retain them.
    nonisolated public func append(_ sampleBuffer: CMSampleBuffer) {
        input.appendDirect(.video(sampleBuffer))
    }

    package func process(_ sampleBuffer: CMSampleBuffer) {
        switch sampleBuffer.formatDescription?.mediaType {
        case .video:
            if sampleBuffer.formatDescription?.isCompressed == true {
                packets.append(.video(sampleBuffer))
            } else {
                outgoing.append(sampleBuffer)
                outputs.forEach { $0.stream(self, didOutput: sampleBuffer) }
            }
        case .audio:
            if sampleBuffer.formatDescription?.isCompressed == true {
                received.append(.video(sampleBuffer))
            } else {
                outgoing.append(sampleBuffer)
            }
        default:
            break
        }
    }

    /// Queues audio for the stream to process asynchronously.
    ///
    /// Submit buffers in order from a synchronous producer. Direct input shares
    /// the mixer FIFO. The stream delivers PCM to its outputs. While sending,
    /// it encodes PCM and forwards compressed Opus packets to associated tracks.
    ///
    /// - Parameters:
    ///   - audioBuffer: A PCM or Opus buffer. Keep its storage read-only while
    ///     the stream or its outputs retain it.
    ///   - when: The increasing host or sample time of the buffer.
    nonisolated public func append(_ audioBuffer: AVAudioBuffer, when: AVAudioTime) {
        input.appendDirect(.audio(audioBuffer, when))
    }

    package func process(_ audioBuffer: AVAudioBuffer, when: AVAudioTime) {
        switch audioBuffer {
        case let audioBuffer as AVAudioPCMBuffer:
            outgoing.append(audioBuffer, when: when)
            outputs.forEach { $0.stream(self, didOutput: audioBuffer, when: when) }
        case let audioBuffer as AVAudioCompressedBuffer:
            packets.append(.audio(audioBuffer, when))
        default:
            break
        }
    }

    /// Passes a network monitoring event to the configured bit rate strategy.
    public func dispatch(_ event: NetworkMonitorEvent) async {
        await bitRateStrategy?.adjustBitrate(event, stream: self)
    }
}

extension RTCStream: RTCTrackDelegate {
    // MARK: RTCTrackDelegate
    nonisolated func track(_ track: RTCTrack, readyStateChanged readyState: RTCTrack.ReadyState) {
    }

    nonisolated func track(_ track: RTCTrack, didOutput buffer: CMSampleBuffer) {
        received.append(.video(buffer))
    }

    nonisolated func track(_ track: RTCTrack, didOutput buffer: AVAudioCompressedBuffer, when: AVAudioTime) {
        received.append(.audio(buffer, when))
    }
}

extension RTCStream: MediaMixerOutput {
    // MARK: MediaMixerOutput
    /// Selects a mixer track for the specified media type.
    ///
    /// - Parameters:
    ///   - id: The track ID, `UInt8.max` for mixed output, or `nil` to disable delivery.
    ///   - mediaType: The audio or video media type to configure. Other types are ignored.
    public func selectTrack(_ id: UInt8?, mediaType: CMFormatDescription.MediaType) {
        trackSelection.selectTrack(id, mediaType: mediaType)
    }

    /// Receives a video buffer from a mixer and schedules it for processing by the stream.
    nonisolated public func mixer(_ mixer: MediaMixer, didOutput sampleBuffer: CMSampleBuffer) {
        input.append(.video(sampleBuffer))
    }

    /// Receives a PCM audio buffer and its timestamp from a mixer and schedules them for processing.
    nonisolated public func mixer(_ mixer: MediaMixer, didOutput buffer: AVAudioPCMBuffer, when: AVAudioTime) {
        input.append(.audio(buffer, when))
    }
}
