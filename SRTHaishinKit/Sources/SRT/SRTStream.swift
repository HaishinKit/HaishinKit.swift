@preconcurrency import AVFoundation
import Combine
import Foundation
import HaishinKit
import libsrt

/// Publishes or plays an MPEG-2 transport stream over an SRT connection.
public actor SRTStream {
    /// The playback buffering duration, in seconds. The default is zero.
    ///
    /// Set this value with ``setBufferTime(_:)`` before playback. It does not affect publishing
    /// or configure the server buffer. Video retains the existing bounded, PTS-sorted queue.
    public private(set) var bufferTime: TimeInterval = 0

    static let supportedAudioCodecs: [AudioCodecSettings.Format] = [.aac]
    static let supportedVideoCodecs: [VideoCodecSettings.Format] = VideoCodecSettings.Format.allCases

    /// The media types expected in the outgoing transport stream.
    public var expectedMedias: Set<AVMediaType> {
        writer.expectedMedias
    }

    /// The current publishing or playback state.
    ///
    /// SRT reports `.publish` and `.play` during local setup. A successful start
    /// reports `.publishing` or `.playing`. A failed or cancelled start returns to `.idle`.
    @Published public private(set) var readyState: StreamReadyState = .idle
    /// The selected mixer video track. `UInt8.max` selects mixed output; `nil` disables video delivery.
    public private(set) var videoTrackId: UInt8? = UInt8.max
    /// The selected mixer audio track. `UInt8.max` selects mixed output; `nil` disables audio delivery.
    public private(set) var audioTrackId: UInt8? = UInt8.max
    package var outputs: [any StreamOutput] = []
    package var bitRateStrategy: (any StreamBitRateStrategy)?
    private lazy var writer = TSWriter()
    private lazy var reader = TSReader()
    package lazy var incoming = IncomingStream(self)
    package lazy var outgoing = OutgoingStream()
    private weak var connection: SRTConnection?
    private var transitionTask: Task<Void, Never>?
    private var ioTasks: [Task<Void, Never>] = []
    private var playback: SRTConnection.Playback?

    /// Errors that can occur when configuring the stream.
    public enum Error: Swift.Error {
        /// The playback buffer duration is outside 0...1 seconds or nonfinite.
        case invalidBufferTime
        /// Buffering cannot be changed while playback is starting or active.
        case invalidState
        /// The requested audio or video codec is not supported.
        case unsupportedCodec
    }

    /// Creates a stream associated with an SRT connection.
    ///
    /// The stream holds a weak reference to the connection. Keep a strong reference
    /// to the connection for the duration of publishing or playback. Releasing its
    /// last strong reference stops the stream asynchronously.
    ///
    /// - Parameter connection: The connection used to send or receive media.
    public init(connection: SRTConnection) {
        self.connection = connection
        Task { await connection.addStream(self) }
    }

    deinit {
        outputs.removeAll()
    }

    /// Sets the local playback buffering duration.
    ///
    /// Video frames remain queued for at least this duration; an attached audio player delays
    /// its playback until this much decoded audio is queued. Without an audio player, video uses its own clock.
    /// Buffering adds latency and cannot guarantee ordering when frames arrive later than the
    /// configured window or when the bounded video queue overflows. Per-frame waiting can batch
    /// multiple frames into one display tick, where a view may display only the latest frame.
    /// Stop playback before changing it.
    /// - Parameter seconds: A finite duration from 0 through 1 second; use `0.3` for 300 milliseconds.
    /// - Throws: ``Error/invalidBufferTime`` for an invalid duration, or ``Error/invalidState``
    ///   while a playback request or playback is active.
    public func setBufferTime(_ seconds: TimeInterval) async throws {
        guard seconds.isFinite, (0...1).contains(seconds) else { throw Error.invalidBufferTime }
        guard readyState != .play, readyState != .playing else { throw Error.invalidState }
        bufferTime = seconds
    }

    /// Starts publishing media over the connection.
    ///
    /// An idle stream enters `.publish` while it checks the connection, then
    /// `.publishing` on success or `.idle` if the connection is unavailable.
    /// If no input formats are available yet, call `setExpectedMedias(_:)` before publishing.
    ///
    /// - Parameter name: Pass `nil` to cancel a pending publish request or stop
    ///   publishing. A non-`nil` string starts publishing and is otherwise ignored.
    public func publish(_ name: String? = "") async {
        guard name != nil else {
            if readyState == .publish || readyState == .publishing { await close() }
            return
        }
        guard let connection, readyState == .idle else { return }
        readyState = .publish
        let start = Task { await startPublishing(connection) }
        transitionTask = start
        await start.value
    }

    /// Starts receiving and playing media from the connection.
    ///
    /// An idle stream enters `.play` while it requests exclusive access to the
    /// connection's input. It enters `.playing` on success or returns to `.idle`
    /// if the connection is unavailable or another stream is receiving.
    /// Await the current stream's ``close()`` before starting playback on another stream.
    ///
    /// - Parameter name: Pass `nil` to cancel a pending playback request or stop
    ///   playback. A non-`nil` string starts playback and is otherwise ignored.
    public func play(_ name: String? = "") async {
        guard name != nil else {
            if readyState == .play || readyState == .playing { await close() }
            return
        }
        guard let connection, readyState == .idle else { return }
        readyState = .play
        let start = Task { await startPlayback(connection) }
        transitionTask = start
        await start.value
    }

    /// Cancels a pending start or stops the active stream, leaving the connection open.
    ///
    /// Concurrent calls wait for the same shutdown. During playback, the stream
    /// stays in `.playing` until its reader stops and releases the connection's input.
    public func close() async {
        switch readyState {
        case .idle:
            return
        case .publish, .play:
            transitionTask?.cancel()
        case .publishing:
            // A failed send can trigger connection.close() and call back here.
            // Waiting for the sender would make it wait for its own completion.
            cancelIO()
            ioTasks.removeAll()
            readyState = .idle
        case .playing:
            if transitionTask == nil {
                cancelIO()
                transitionTask = Task { await stopPlayback() }
            }
        }
        await transitionTask?.value
    }

    /// Sets the media types included in the outgoing transport stream.
    ///
    /// Use `[.audio]`, `[.video]`, or `[.audio, .video]`. Publishing also adds media types
    /// for which input formats are already available. Set this explicitly when starting
    /// to publish before supplying media buffers.
    ///
    /// - Parameter expectedMedias: The media types the transport stream should contain.
    public func setExpectedMedias(_ expectedMedias: Set<AVMediaType>) {
        writer.expectedMedias = expectedMedias
    }
}

extension SRTStream: _Stream {
    /// Sets the audio encoding settings.
    ///
    /// - Parameter audioSettings: Settings that select AAC encoding.
    /// - Throws: `Error.unsupportedCodec` if the format is not AAC.
    public func setAudioSettings(_ audioSettings: AudioCodecSettings) throws {
        guard Self.supportedAudioCodecs.contains(audioSettings.format) else {
            throw Error.unsupportedCodec
        }
        outgoing.audioSettings = audioSettings
    }

    /// Applies video settings after validating SRT's publishing formats and codec strategy setup.
    /// - Parameter videoSettings: Replacement settings; current SRT publishing supports H.264 and HEVC.
    /// - Throws: `Error.unsupportedCodec` for a transport-incompatible selection, or a registered factory's setup/update error.
    /// Registering another codec does not extend SRT packet formats or negotiation.
    public func setVideoSettings(_ videoSettings: VideoCodecSettings) throws {
        if let codec = videoSettings.codec, !Set<VideoCodecType>([.h264, .hevc]).contains(codec) {
            throw Error.unsupportedCodec
        }
        guard Self.supportedVideoCodecs.contains(videoSettings.format) else {
            throw Error.unsupportedCodec
        }
        try outgoing.setVideoSettings(videoSettings)
    }

    /// Supplies a video sample buffer for publishing.
    ///
    /// Uncompressed video is queued for encoding and delivered to stream outputs.
    /// Compressed video is passed to the transport stream writer. Other media types are ignored.
    ///
    /// - Parameter sampleBuffer: The video sample buffer to append.
    public func append(_ sampleBuffer: CMSampleBuffer) {
        switch sampleBuffer.formatDescription?.mediaType {
        case .video:
            if sampleBuffer.formatDescription?.isCompressed == true {
                writer.videoFormat = sampleBuffer.formatDescription
                writer.append(sampleBuffer)
            } else {
                outgoing.append(sampleBuffer)
                outputs.forEach { $0.stream(self, didOutput: sampleBuffer) }
            }
        default:
            break
        }
    }

    /// Supplies an audio buffer for publishing.
    ///
    /// PCM audio is queued for encoding and delivered to stream outputs.
    /// Compressed audio is passed to the transport stream writer.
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
            writer.audioFormat = audioBuffer.format
            writer.append(audioBuffer, when: when)
        default:
            break
        }
    }

    /// Passes a network monitoring event to the configured bit rate strategy.
    public func dispatch(_ event: NetworkMonitorEvent) async {
        await bitRateStrategy?.adjustBitrate(event, stream: self)
    }
}

extension SRTStream: MediaMixerOutput {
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

extension SRTStream {
    private func startPublishing(_ connection: SRTConnection) async {
        defer { transitionTask = nil }
        guard !Task.isCancelled, await connection.prepareStream(self), !Task.isCancelled else {
            readyState = .idle
            return
        }
        outgoing.startRunning()
        if outgoing.videoInputFormat != nil {
            writer.expectedMedias.insert(.video)
        }
        if outgoing.audioInputFormat != nil {
            writer.expectedMedias.insert(.audio)
        }
        if writer.expectedMedias.isEmpty {
            logger.error("Please set expected media.")
        }
        // Capture this session's streams before any of the tasks can run.
        ioTasks = [
            Task { [video = outgoing.videoOutputStream] in
                for await buffer in video {
                    guard !Task.isCancelled else { break }
                    append(buffer)
                }
            },
            Task { [audio = outgoing.audioOutputStream] in
                for await buffer in audio {
                    guard !Task.isCancelled else { break }
                    append(buffer.0, when: buffer.1)
                }
            },
            Task { [input = outgoing.videoInputStream] in
                for await buffer in input {
                    guard !Task.isCancelled else { break }
                    outgoing.append(video: buffer)
                }
            },
            Task { [weak connection, output = writer.output] in
                for await data in output {
                    guard !Task.isCancelled, let connection else { break }
                    await connection.send(data)
                }
            }
        ]
        readyState = .publishing
    }

    private func startPlayback(_ connection: SRTConnection) async {
        defer { transitionTask = nil }
        guard !Task.isCancelled, let reservation = await connection.beginPlayback(for: self),
              !Task.isCancelled else {
            readyState = .idle
            return
        }
        playback = reservation
        ioTasks = [
            Task { [inputs = reservation.inputs] in
                for await data in inputs {
                    guard !Task.isCancelled else { break }
                    _ = reader.read(data)
                }
            },
            Task { [output = reader.output, bufferTime] in
                guard !Task.isCancelled else { return }
                await incoming.startRunning(bufferTime: bufferTime)
                for await buffer in output {
                    guard !Task.isCancelled else { break }
                    await incoming.append(buffer.1)
                }
            }
        ]
        readyState = .playing
    }

    private func cancelIO() {
        ioTasks.forEach { $0.cancel() }
        writer.clear()
        reader.clear()
        outgoing.stopRunning()
    }

    private func stopPlayback() async {
        for task in ioTasks { await task.value }
        ioTasks.removeAll()
        await incoming.stopRunning()
        playback = nil
        readyState = .idle
        transitionTask = nil
    }
}
