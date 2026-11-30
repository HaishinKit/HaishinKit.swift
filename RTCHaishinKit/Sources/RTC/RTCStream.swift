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
    /// The selected mixer video track. `UInt8.max` selects mixed output; `nil` disables video delivery.
    public private(set) var videoTrackId: UInt8? = UInt8.max
    /// The selected mixer audio track. `UInt8.max` selects mixed output; `nil` disables audio delivery.
    public private(set) var audioTrackId: UInt8? = UInt8.max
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
    private nonisolated let videoInputQueue = RTCVideoInputQueue()
    private var negotiatedVideoCodec: VideoCodecType?
    private var sendingTasks: [Task<Void, Never>] = []

    /// Creates a WebRTC media stream with default encoding settings.
    public init() {
    }

    /// Starts sending, receiving, or both. Inactive/unknown stops both pipelines.
    /// Reapplying a direction does not create additional encoder consumers.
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
            videoInputQueue.setEnabled(true)
        default:
            videoInputQueue.setEnabled(false)
            await incoming.stopRunning()
        }
    }

    /// Removes associated tracks and stops both media pipelines.
    /// This method does not close the peer connection.
    public func close() async {
        await setDirection(.inactive)
        for track in tracks {
            await track.detach(from: self)
        }
        negotiatedVideoCodec = nil
    }

    private func startSending() {
        guard sendingTasks.isEmpty else { return }
        outgoing.startRunning()
        // Obtain the streams before launching consumers so a later restart cannot
        // replace their continuations before the tasks have started.
        let audioOutput = outgoing.audioOutputStream
        let videoOutput = outgoing.videoOutputStream
        let videoInput = outgoing.videoInputStream
        sendingTasks = [
            Task {
                for await audio in audioOutput {
                    guard !Task.isCancelled else { break }
                    append(audio.0, when: audio.1)
                }
            },
            Task {
                for await video in videoOutput {
                    guard !Task.isCancelled else { break }
                    append(video)
                }
            },
            Task {
                for await video in videoInput {
                    guard !Task.isCancelled else { break }
                    outgoing.append(video: video)
                }
            }
        ]
    }

    private func stopSending() {
        sendingTasks.forEach { $0.cancel() }
        sendingTasks.removeAll()
        outgoing.stopRunning()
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
        outputs.forEach { $0.stream(self, didOutput: buffer) }
    }

    package func didReceive(_ buffer: AVAudioBuffer, when: AVAudioTime) {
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

    /// Processes an audio or video sample buffer.
    ///
    /// Uncompressed buffers are queued for encoding. Compressed video is sent to
    /// associated tracks, while compressed audio is passed to incoming media processing.
    /// Uncompressed video is also delivered to stream outputs. VP9 compressed input
    /// must contain one raw frame per sample; multi-frame superframes are discarded.
    /// For VP8/VP9 publishing, supply input at the configured `expectedFrameRate`
    /// (30 fps when nil); remote frame-rate limits validate this hint, not sample cadence.
    ///
    /// - Parameter sampleBuffer: The sample buffer to process.
    public func append(_ sampleBuffer: CMSampleBuffer) {
        switch sampleBuffer.formatDescription?.mediaType {
        case .video:
            if sampleBuffer.formatDescription?.isCompressed == true {
                Task {
                    for track in tracks {
                        await track.send(sampleBuffer, from: self)
                    }
                }
            } else {
                outgoing.append(sampleBuffer)
                outputs.forEach { $0.stream(self, didOutput: sampleBuffer) }
            }
        case .audio:
            if sampleBuffer.formatDescription?.isCompressed == true {
                Task { await incoming.append(sampleBuffer) }
            } else {
                outgoing.append(sampleBuffer)
            }
        default:
            break
        }
    }

    /// Supplies audio for encoding or transmission.
    ///
    /// PCM audio is queued for encoding and delivered to stream outputs.
    /// Compressed audio is sent to associated tracks.
    ///
    /// - Parameters:
    ///   - audioBuffer: The PCM or compressed audio buffer.
    ///   - when: The timestamp associated with the buffer.
    public func append(_ audioBuffer: AVAudioBuffer, when: AVAudioTime) {
        switch audioBuffer {
        case let audioBuffer as AVAudioPCMBuffer:
            outgoing.append(audioBuffer, when: when)
            outputs.forEach { $0.stream(self, didOutput: audioBuffer, when: when) }
        case let audioBuffer as AVAudioCompressedBuffer:
            Task {
                for track in tracks {
                    await track.send(audioBuffer, when: when, from: self)
                }
            }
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
        let queue = videoInputQueue
        queue.append { [weak self] generation in
            guard let self else { return }
            await self.incoming.appendVideo(buffer, ifCurrent: { queue.isCurrent(generation) })
        }
    }

    nonisolated func track(_ track: RTCTrack, didOutput buffer: AVAudioCompressedBuffer, when: AVAudioTime) {
        Task {
            await incoming.append(buffer, when: when)
        }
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
        switch mediaType {
        case .audio:
            audioTrackId = id
        case .video:
            videoTrackId = id
        default:
            break
        }
    }

    /// Receives a video buffer from a mixer and schedules it for processing by the stream.
    nonisolated public func mixer(_ mixer: MediaMixer, didOutput sampleBuffer: CMSampleBuffer) {
        Task { await append(sampleBuffer) }
    }

    /// Receives a PCM audio buffer and its timestamp from a mixer and schedules them for processing.
    nonisolated public func mixer(_ mixer: MediaMixer, didOutput buffer: AVAudioPCMBuffer, when: AVAudioTime) {
        Task { await append(buffer, when: when) }
    }
}
