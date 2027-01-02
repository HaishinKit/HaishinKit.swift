@preconcurrency import AVFAudio
import AVFoundation
import Combine
import HaishinKit

#if canImport(UIKit)
import UIKit
typealias View = UIView
#endif

#if canImport(AppKit) && !targetEnvironment(macCatalyst)
import AppKit
typealias View = NSView
#endif

/// Publishes or plays a one-way media stream over an RTMP connection.
///
/// Direct input and mixer callbacks share one FIFO, including during preview
/// before publishing. The stream actor processes queued input asynchronously.
/// Keep sample storage read-only and use increasing timestamps within each track.
public actor RTMPStream {
    /// The playback buffering duration, in seconds. The default is zero.
    ///
    /// Set this value with ``setBufferTime(_:)`` before playback. It does not affect publishing
    /// or configure the server buffer. Video retains the existing bounded, PTS-sorted queue.
    public private(set) var bufferTime: TimeInterval = 0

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
        guard !isStartingPlayback, readyState != .play, readyState != .playing else { throw Error.invalidState }
        bufferTime = seconds
    }

    /// The error domain code.
    public enum Error: Swift.Error {
        /// An invalid internal stare.
        case invalidState
        /// The requested operation timed out.
        case requestTimedOut
        /// A request fails.
        case requestFailed(response: RTMPResponse)
        /// The playback buffer duration is outside 0...1 seconds or nonfinite.
        case invalidBufferTime
        /// An unsupported codec.
        case unsupportedCodec
    }

    /// NetStatusEvent#info.code for NetStream
    /// - seealso: https://help.adobe.com/en_US/air/reference/html/flash/events/NetStatusEvent.html#NET_STATUS
    public enum Code: String {
        case bufferEmpty               = "NetStream.Buffer.Empty"
        case bufferFlush               = "NetStream.Buffer.Flush"
        case bufferFull                = "NetStream.Buffer.Full"
        case connectClosed             = "NetStream.Connect.Closed"
        case connectFailed             = "NetStream.Connect.Failed"
        case connectRejected           = "NetStream.Connect.Rejected"
        case connectSuccess            = "NetStream.Connect.Success"
        case drmUpdateNeeded           = "NetStream.DRM.UpdateNeeded"
        case failed                    = "NetStream.Failed"
        case multicastStreamReset      = "NetStream.MulticastStream.Reset"
        case pauseNotify               = "NetStream.Pause.Notify"
        case playFailed                = "NetStream.Play.Failed"
        case playFileStructureInvalid  = "NetStream.Play.FileStructureInvalid"
        case playInsufficientBW        = "NetStream.Play.InsufficientBW"
        case playNoSupportedTrackFound = "NetStream.Play.NoSupportedTrackFound"
        case playReset                 = "NetStream.Play.Reset"
        case playStart                 = "NetStream.Play.Start"
        case playStop                  = "NetStream.Play.Stop"
        case playStreamNotFound        = "NetStream.Play.StreamNotFound"
        case playTransition            = "NetStream.Play.Transition"
        case playUnpublishNotify       = "NetStream.Play.UnpublishNotify"
        case publishBadName            = "NetStream.Publish.BadName"
        case publishIdle               = "NetStream.Publish.Idle"
        case publishStart              = "NetStream.Publish.Start"
        case recordAlreadyExists       = "NetStream.Record.AlreadyExists"
        case recordFailed              = "NetStream.Record.Failed"
        case recordNoAccess            = "NetStream.Record.NoAccess"
        case recordStart               = "NetStream.Record.Start"
        case recordStop                = "NetStream.Record.Stop"
        case recordDiskQuotaExceeded   = "NetStream.Record.DiskQuotaExceeded"
        case secondScreenStart         = "NetStream.SecondScreen.Start"
        case secondScreenStop          = "NetStream.SecondScreen.Stop"
        case seekFailed                = "NetStream.Seek.Failed"
        case seekInvalidTime           = "NetStream.Seek.InvalidTime"
        case seekNotify                = "NetStream.Seek.Notify"
        case stepNotify                = "NetStream.Step.Notify"
        case unpauseNotify             = "NetStream.Unpause.Notify"
        case unpublishSuccess          = "NetStream.Unpublish.Success"
        case videoDimensionChange      = "NetStream.Video.DimensionChange"

        public var level: String {
            switch self {
            case .bufferEmpty:
                return "status"
            case .bufferFlush:
                return "status"
            case .bufferFull:
                return "status"
            case .connectClosed:
                return "status"
            case .connectFailed:
                return "error"
            case .connectRejected:
                return "error"
            case .connectSuccess:
                return "status"
            case .drmUpdateNeeded:
                return "status"
            case .failed:
                return "error"
            case .multicastStreamReset:
                return "status"
            case .pauseNotify:
                return "status"
            case .playFailed:
                return "error"
            case .playFileStructureInvalid:
                return "error"
            case .playInsufficientBW:
                return "warning"
            case .playNoSupportedTrackFound:
                return "status"
            case .playReset:
                return "status"
            case .playStart:
                return "status"
            case .playStop:
                return "status"
            case .playStreamNotFound:
                return "error"
            case .playTransition:
                return "status"
            case .playUnpublishNotify:
                return "status"
            case .publishBadName:
                return "error"
            case .publishIdle:
                return "status"
            case .publishStart:
                return "status"
            case .recordAlreadyExists:
                return "status"
            case .recordFailed:
                return "error"
            case .recordNoAccess:
                return "error"
            case .recordStart:
                return "status"
            case .recordStop:
                return "status"
            case .recordDiskQuotaExceeded:
                return "error"
            case .secondScreenStart:
                return "status"
            case .secondScreenStop:
                return "status"
            case .seekFailed:
                return "error"
            case .seekInvalidTime:
                return "error"
            case .seekNotify:
                return "status"
            case .stepNotify:
                return "status"
            case .unpauseNotify:
                return "status"
            case .unpublishSuccess:
                return "status"
            case .videoDimensionChange:
                return "status"
            }
        }

        func status(_ description: String) -> RTMPStatus {
            return .init(code: rawValue, level: level, description: description)
        }
    }

    /// The type of publish options.
    public enum HowToPublish: String, Sendable {
        /// Publish with server-side recording.
        case record
        /// Publish with server-side recording which is to append file if exists.
        case append
        /// Publish with server-side recording which is to append and ajust time file if exists.
        case appendWithGap
        /// Publish.
        case live
    }

    static let defaultID: UInt32 = 0
    static let supportedAudioCodecs: [AudioCodecSettings.Format] = [.aac, .opus]
    static let supportedVideoCodecs: [VideoCodecSettings.Format] = VideoCodecSettings.Format.allCases

    /// The RTMPStream metadata.
    public private(set) var metadata: AMFArray = .init(count: 0)
    /// The RTMPStreamInfo object whose properties contain data.
    public private(set) var info = RTMPStreamInfo()
    /// The object encoding (AMF). Framework supports AMF0 only.
    public private(set) var objectEncoding = RTMPConnection.defaultObjectEncoding
    /// The boolean value that indicates audio samples allow access or not.
    public private(set) var audioSampleAccess = true
    /// The boolean value that indicates video samples allow access or not.
    public private(set) var videoSampleAccess = true
    /// Video frames per second over the last measured interval, initially zero.
    /// Call updateStatistics on the session or connection to drive measurement.
    @Published public private(set) var currentFPS: UInt16 = 0
    /// The ready state of stream.
    @Published public private(set) var readyState: StreamReadyState = .idle
    /// The stream of events you receive RTMP status events from a service.
    public var status: AsyncStream<RTMPStatus> {
        AsyncStream { continuation in
            statusContinuation = continuation
        }
    }
    /// The stream's name used for FMLE-compatible sequences.
    public private(set) var fcPublishName: String?

    /// The current video source ID, `UInt8.max` for mixed video, or `nil` for no video.
    /// The selection can be read synchronously from any executor.
    nonisolated public var videoTrackId: UInt8? { trackSelection.videoTrackId }
    /// The current audio selection, readable synchronously from any executor.
    /// Only `UInt8.max` delivers mixed audio. Source IDs and `nil` disable delivery.
    nonisolated public var audioTrackId: UInt8? { trackSelection.audioTrackId }

    private var isPaused = false
    private var startedAt = Date() {
        didSet {
            dataTimestamps.removeAll()
        }
    }
    package var outputs: [any StreamOutput] = []
    private var frameCount: UInt64 = 0
    private var frameSampleTime: Int64?
    private var howToPublish: RTMPStream.HowToPublish = .live
    private var timeoutTask: Task<Void, Never>?
    private var continuation: CheckedContinuation<RTMPResponse, any Swift.Error>? {
        didSet {
            timeoutTask?.cancel()
            if continuation == nil {
                expectedResponse = nil
                timeoutTask = nil
            } else {
                timeoutTask = Task { [weak self, requestTimeout] in
                    do { try await Task.sleep(nanoseconds: requestTimeout * 1_000_000) } catch { return }
                    await self?.timeOut()
                }
            }
        }
    }
    private var dataTimestamps: [String: Date] = .init()
    private var audioTimestamp: RTMPTimestamp<AVAudioTime> = .init()
    private var videoTimestamp: RTMPTimestamp<CMTime> = .init()
    private var requestTimeout = RTMPConnection.defaultRequestTimeout
    private var expectedResponse: Code?
    package var bitRateStrategy: (any StreamBitRateStrategy)?
    private var statusContinuation: AsyncStream<RTMPStatus>.Continuation?
    private(set) var id: UInt32 = RTMPStream.defaultID
    private nonisolated let trackSelection = MixerTrackSelection()
    package nonisolated let input = MediaQueue<StreamSample>(isVideo: { $0.isImage })
    package lazy var incoming = IncomingStream(self)
    package lazy var outgoing = OutgoingStream()
    private weak var connection: RTMPConnection?
    private var isStartingPlayback = false
    private var sessionGeneration: UInt64 = 0
    private var isClosing = false

    private func timeOut() {
        guard !Task.isCancelled else { return }
        continuation?.resume(throwing: Error.requestTimedOut)
        continuation = nil
    }

    private var audioFormat: AVAudioFormat? {
        didSet {
            guard audioFormat != oldValue else {
                return
            }
            switch readyState {
            case .publishing:
                guard let message = RTMPAudioMessage(streamId: id, timestamp: 0, formatDescription: audioFormat?.formatDescription) else {
                    return
                }
                doOutput(oldValue == nil ? .zero : .one, chunkStreamId: .audio, message: message)
            default:
                break
            }
        }
    }

    private var vpxConfiguration: (codec: RTMPVideoFourCC, record: VPDecoderConfigurationRecord)?
    private var av1Configuration: AV1DecoderConfigurationRecord?
    private var videoFormat: CMFormatDescription? {
        didSet {
            guard videoFormat != oldValue else {
                return
            }
            switch readyState {
            case .publishing:
                guard let message = RTMPVideoMessage(streamId: id, timestamp: 0, formatDescription: videoFormat) else {
                    return
                }
                doOutput(oldValue == nil ? .zero : .one, chunkStreamId: .video, message: message)
            default:
                break
            }
        }
    }

    /// Creates a new stream.
    public init(connection: RTMPConnection, fcPublishName: String? = nil) {
        self.connection = connection
        self.fcPublishName = fcPublishName
        self.requestTimeout = connection.requestTimeout
        startInput()
        Task {
            await connection.addStream(self)
            if await connection.connected {
                await createStream()
            }
        }
    }

    deinit {
        outputs.removeAll()
    }

    /// Plays a live stream from a server.
    /// - Parameter arguments: The stream name followed by optional server arguments.
    ///   Omit the name to stop active playback.
    /// - Returns: The server response to the play or close request.
    /// - Throws: `Error.invalidState` if startup is interrupted or the stream is busy,
    ///   or a request error if the server rejects the command or times out.
    public func play(_ arguments: (any Sendable)?...) async throws -> RTMPResponse {
        guard let name = arguments.first as? String else {
            switch readyState {
            case .playing:
                info.resourceName = nil
                return try await close()
            default:
                throw Error.invalidState
            }
        }
        guard readyState == .idle, !isStartingPlayback, !isClosing else { throw Error.invalidState }
        let generation = sessionGeneration
        isStartingPlayback = true
        do {
            audioFormat = nil
            videoFormat = nil
            av1Configuration = nil
            vpxConfiguration = nil
            audioTimestamp.clear()
            videoTimestamp.clear()
            await incoming.startRunning(bufferTime: bufferTime)
            guard generation == sessionGeneration else { throw Error.invalidState }
            isStartingPlayback = false
            let response = try await withCheckedThrowingContinuation { continuation in
                // A peer can respond as soon as observers see the play request.
                readyState = .play
                expectedResponse = Code.playStart
                self.continuation = continuation
                doOutput(.zero, chunkStreamId: .command, message: RTMPCommandMessage(
                    streamId: id,
                    transactionId: 0,
                    objectEncoding: objectEncoding,
                    commandName: "play",
                    commandObject: nil,
                    arguments: arguments
                ))
            }
            guard generation == sessionGeneration, readyState == .play else { throw Error.invalidState }
            startedAt = .init()
            readyState = .playing
            info.resourceName = name
            return response
        } catch {
            guard generation == sessionGeneration else { throw error }
            await incoming.stopRunning()
            guard generation == sessionGeneration else { throw error }
            outgoing.stopRunning()
            readyState = .idle
            throw error
        }
    }

    /// Seeks the keyframe.
    public func seek(_ offset: Double) async throws {
        guard readyState == .playing else {
            throw Error.invalidState
        }
        doOutput(.zero, chunkStreamId: .command, message: RTMPCommandMessage(
            streamId: id,
            transactionId: 0,
            objectEncoding: objectEncoding,
            commandName: "seek",
            commandObject: nil,
            arguments: [offset]
        ))
    }

    /// Sends streaming audio, video and data messages using generated stream metadata.
    /// - Parameters:
    ///   - name: The stream name, or `nil` to stop publishing.
    ///   - type: The publishing mode.
    /// - Returns: The server response to the publish or close request.
    /// - Throws: `Error.invalidState` if startup is interrupted or the stream is busy,
    ///   or a request error if the server rejects the command or times out.
    public func publish(_ name: String?, type: RTMPStream.HowToPublish = .live) async throws -> RTMPResponse {
        try await publish(name, type: type, metadata: { $0 })
    }

    /// Sends streaming audio, video and data messages from the client.
    ///
    /// - Parameters:
    ///   - name: The stream name, or nil to stop publishing.
    ///   - type: The publishing mode.
    ///   - metadata: A callback that receives generated stream metadata after publishing is accepted,
    ///     immediately before the initial onMetaData message is sent. Return the fields to send,
    ///     or nil to skip that message. An empty object sends an empty metadata message.
    ///     The callback runs synchronously on the stream actor, once per successful publish call.
    ///     It is not retained for later calls and is not invoked when name is nil or publishing fails.
    /// - Returns: The server response to the publish or close request.
    /// - Throws: `Error.invalidState` if the connection closes during startup or the stream
    ///   is busy, or a request error if the server rejects the command or times out.
    public func publish(_ name: String?, type: RTMPStream.HowToPublish = .live, metadata: @Sendable (AMFObject) -> AMFObject?) async throws -> RTMPResponse {
        guard let name else {
            switch readyState {
            case .publishing:
                return try await close()
            default:
                throw Error.invalidState
            }
        }
        guard readyState == .idle, !isStartingPlayback, !isClosing else {
            throw Error.invalidState
        }
        let generation = sessionGeneration
        do {
            audioFormat = nil
            videoFormat = nil
            av1Configuration = nil
            vpxConfiguration = nil
            audioTimestamp.clear()
            videoTimestamp.clear()
            let response = try await withCheckedThrowingContinuation { continuation in
                readyState = .publish
                expectedResponse = Code.publishStart
                self.continuation = continuation
                doOutput(.zero, chunkStreamId: .command, message: RTMPCommandMessage(
                    streamId: id,
                    transactionId: 0,
                    objectEncoding: objectEncoding,
                    commandName: "publish",
                    commandObject: nil,
                    arguments: [name, type.rawValue]
                ))
            }
            await input.flush()
            guard generation == sessionGeneration, readyState == .publish else { throw Error.invalidState }
            info.resourceName = name
            howToPublish = type
            startedAt = .init()
            let metadata = metadata(makeMetadata()).map { AMFArray($0) }
            self.metadata = metadata ?? .init(count: 0)
            readyState = .publishing
            if let metadata {
                try? send("@setDataFrame", arguments: "onMetaData", metadata)
            }
            startEncoding()
            return response
        } catch {
            if generation == sessionGeneration { readyState = .idle }
            throw error
        }
    }

    /// Stops playback or publishing and releases the active media pipelines.
    ///
    /// Stop submitting input before closing. This call waits for accepted input
    /// and packets already emitted by the codecs. A native encoder may still
    /// have pending frames, and delivery to the remote peer is not guaranteed.
    /// Closing interrupts a pending pause or resume. Wait for the response
    /// before starting another session.
    /// - Returns: The server's response to the close request.
    /// - Throws: `Error.invalidState` for an inactive or busy stream, or a
    ///   request error if the server rejects the command or the request times out.
    public func close() async throws -> RTMPResponse {
        guard !isClosing, readyState == .playing || readyState == .publishing else {
            throw Error.invalidState
        }
        isClosing = true
        defer { isClosing = false }
        let generation = sessionGeneration
        // A pause request must never prevent connection teardown or lose its waiter.
        continuation?.resume(throwing: Error.invalidState)
        continuation = nil
        isPaused = false
        await input.finish()
        await outgoing.flush()
        outgoing.stopRunning()
        await incoming.stopRunning()
        av1Configuration = nil
        vpxConfiguration = nil
        guard generation == sessionGeneration else {
            startInput()
            throw Error.invalidState
        }
        return try await withCheckedThrowingContinuation { continutation in
            self.continuation = continutation
            switch readyState {
            case .playing:
                expectedResponse = Code.playStop
            case .publishing:
                expectedResponse = Code.unpublishSuccess
            default:
                break
            }
            doOutput(.zero, chunkStreamId: .command, message: RTMPCommandMessage(
                streamId: id,
                transactionId: 0,
                objectEncoding: objectEncoding,
                commandName: "closeStream",
                commandObject: nil,
                arguments: []
            ))
            readyState = .idle
            startInput()
        }
    }

    /// Sends a message on a published stream to all subscribing clients.
    ///
    /// ```
    /// // To add a metadata to a live stream sent to an RTMP Service.
    /// stream.send("@setDataFrame", "onMetaData", metaData)
    /// // To clear a metadata that has already been set in the stream.
    /// stream.send("@clearDataFrame", "onMetaData");
    /// ```
    ///
    /// - Parameters:
    ///   - handlerName: The message to send.
    ///   - arguments: Optional arguments.
    ///   - isResetTimestamp: A workaround option for sending timestamps as 0 in some services.
    public func send(_ handlerName: String, arguments: (any Sendable)?..., isResetTimestamp: Bool = false) throws {
        guard readyState == .publishing else {
            throw Error.invalidState
        }
        if isResetTimestamp {
            dataTimestamps[handlerName] = nil
        }
        let dataWasSent = dataTimestamps[handlerName] == nil ? false : true
        let timestmap: UInt32 = dataWasSent ? UInt32((dataTimestamps[handlerName]?.timeIntervalSinceNow ?? 0) * -1000) : UInt32(startedAt.timeIntervalSinceNow * -1000)
        doOutput(
            dataWasSent ? RTMPChunkType.one : RTMPChunkType.zero,
            chunkStreamId: .data,
            message: RTMPDataMessage(
                streamId: id,
                objectEncoding: objectEncoding,
                timestamp: timestmap,
                handlerName: handlerName,
                arguments: arguments
            )
        )
        dataTimestamps[handlerName] = .init()
    }

    /// Incoming audio plays on a stream or not.
    public func receiveAudio(_ receiveAudio: Bool) async throws {
        guard readyState == .playing else {
            throw Error.invalidState
        }
        doOutput(.zero, chunkStreamId: .command, message: RTMPCommandMessage(
            streamId: id,
            transactionId: 0,
            objectEncoding: objectEncoding,
            commandName: "receiveAudio",
            commandObject: nil,
            arguments: [receiveAudio]
        ))
    }

    /// Incoming video plays on a stream or not.
    public func receiveVideo(_ receiveVideo: Bool) async throws {
        guard readyState == .playing else {
            throw Error.invalidState
        }
        doOutput(.zero, chunkStreamId: .command, message: RTMPCommandMessage(
            streamId: id,
            transactionId: 0,
            objectEncoding: objectEncoding,
            commandName: "receiveVideo",
            commandObject: nil,
            arguments: [receiveVideo]
        ))
    }

    /// Requests a playback state change.
    /// - Parameter paused: True to pause playback, false to resume it.
    /// - Returns: The server's acknowledgment of the requested state.
    /// - Throws: `Error.invalidState` when inactive, busy or interrupted by close,
    ///   or a request error if the server rejects the command or times out.
    public func pause(_ paused: Bool) async throws -> RTMPResponse {
        guard readyState == .playing, !isClosing, continuation == nil else {
            throw Error.invalidState
        }
        return try await withCheckedThrowingContinuation { continuation in
            expectedResponse = paused ? Code.pauseNotify : Code.unpauseNotify
            self.continuation = continuation
            doOutput(.zero, chunkStreamId: .command, message: RTMPCommandMessage(
                streamId: id,
                transactionId: 0,
                objectEncoding: objectEncoding,
                commandName: "pause",
                commandObject: nil,
                arguments: [paused, floor(startedAt.timeIntervalSinceNow * -1000)]
            ))
        }
    }

    /// Pauses or resumes playback of a stream.
    public func togglePause() async throws -> RTMPResponse {
        try await pause(!isPaused)
    }

    func doOutput(_ type: RTMPChunkType, chunkStreamId: RTMPChunkStreamId, message: some RTMPMessage) {
        info.byteCount += connection?.doOutput(type, chunkStreamId: chunkStreamId, message: message) ?? 0
    }

    func dispatch(_ message: some RTMPMessage, type: RTMPChunkType) async {
        info.byteCount += message.payload.count
        switch message {
        case let message as RTMPCommandMessage:
            let response = RTMPResponse(message)
            switch message.commandName {
            case "onStatus":
                switch response.status?.level {
                case "status":
                    // During playback, only NetStream.Play.Start is awaited, as it follows the next sequence.
                    // 1. NetStream.Play.Rest
                    // 2. NetStream.Play.Start
                    if let code = response.status?.code, expectedResponse?.rawValue == code {
                        // Apply the response before another actor turn can start a new request.
                        if expectedResponse == .pauseNotify { isPaused = true }
                        if expectedResponse == .unpauseNotify { isPaused = false }
                        continuation?.resume(returning: response)
                        continuation = nil
                    }
                default:
                    continuation?.resume(throwing: Error.requestFailed(response: response))
                    continuation = nil
                }
                _ = response.status.map {
                    statusContinuation?.yield($0)
                }
            default:
                logger.info(message)
            }
        case let message as RTMPAudioMessage:
            await append(message, type: type)
        case let message as RTMPVideoMessage:
            await append(message, type: type)
        case let message as RTMPDataMessage:
            switch message.handlerName {
            case "onMetaData":
                metadata = message.arguments[0] as? AMFArray ?? .init(count: 0)
            case "|RtmpSampleAccess":
                audioSampleAccess = message.arguments[0] as? Bool ?? true
                videoSampleAccess = message.arguments[1] as? Bool ?? true
            default:
                break
            }
        case let message as RTMPUserControlMessage:
            switch message.event {
            case .bufferEmpty:
                statusContinuation?.yield(Code.bufferEmpty.status(""))
            case .bufferFull:
                statusContinuation?.yield(Code.bufferFull.status(""))
            default:
                break
            }
        default:
            break
        }
    }

    func createStream() async {
        if let fcPublishName {
            // FMLE-compatible sequences
            async let _ = connection?.call("releaseStream", arguments: fcPublishName)
            async let _ = connection?.call("FCPublish", arguments: fcPublishName)
        }
        do {
            let response = try await connection?.call("createStream")
            guard let first = response?.arguments.first as? Double else {
                return
            }
            id = UInt32(first)
            readyState = .idle
        } catch {
            logger.error(error)
        }
    }

    func closeFromConnection() async {
        // A connection can close during decoder startup, while waiting for
        // a server reply or while draining the preview queue after acknowledgement.
        guard !isClosing else {
            // A suspended close may still be draining codec packets. Prevent
            // their submission as soon as the connection starts tearing down.
            if readyState != .idle { readyState = .idle }
            sessionGeneration &+= 1
            continuation?.resume(throwing: Error.invalidState)
            continuation = nil
            return
        }
        if isStartingPlayback || readyState == .play || readyState == .publish {
            isClosing = true
            defer { isClosing = false }
            sessionGeneration &+= 1
            continuation?.resume(throwing: Error.invalidState)
            continuation = nil
            if isStartingPlayback || readyState == .play {
                isStartingPlayback = false
                await incoming.stopRunning()
            }
            readyState = .idle
            return
        }
        if fcPublishName == nil || readyState == .playing {
            _ = try? await close()
            return
        }
        guard let fcPublishName, readyState == .publishing else {
            return
        }
        isClosing = true
        defer { isClosing = false }
        await input.finish()
        await outgoing.flush()
        outgoing.stopRunning()
        readyState = .idle
        startInput()
        async let _ = try? connection?.call("FCUnpublish", arguments: fcPublishName)
        async let _ = try? connection?.call("deleteStream", arguments: id)
    }

    private func append(_ message: RTMPAudioMessage, type: RTMPChunkType) async {
        audioTimestamp.update(message, chunkType: type)
        guard message.codec.isSupported, message.payload.count >= message.codec.headerSize else {
            return
        }
        switch message.payload[1] {
        case RTMPAACPacketType.seq.rawValue:
            audioFormat = message.makeAudioFormat()
        case RTMPAACPacketType.raw.rawValue:
            if audioFormat == nil {
                audioFormat = message.makeAudioFormat()
            }
            if let audioFormat, message.payload.count > message.codec.headerSize {
                // Keep bytes and time stable until the asynchronous decoder consumes them.
                let packet = AVAudioCompressedBuffer(format: audioFormat, packetCapacity: 1,
                    maximumPacketSize: message.payload.count - message.codec.headerSize)
                message.copyMemory(packet)
                let timestamp = audioTimestamp.value
                await incoming.append(packet, when: timestamp)
            }
        default:
            break
        }
    }

    private func append(_ message: RTMPVideoMessage, type: RTMPChunkType) async {
        videoTimestamp.update(message, chunkType: type)
        let timestamp = videoTimestamp.value
        guard RTMPTagType.video.headerSize <= message.payload.count && message.isSupported else {
            return
        }
        if let codec = message.videoFourCC, [.av1, .vp8, .vp9].contains(codec),
           !VideoCodecRegistry.shared.availableCapabilities.decoding.contains(VideoCodecType(rawValue: codec.rawValue)) {
            // Keep supported audio running when no matching video decoder is available.
            if message.packetType == RTMPVideoPacketType.sequenceStart.rawValue {
                logger.info("Video is ignored because no decoder capability is available for the received codec.")
            }
            av1Configuration = nil
            vpxConfiguration = nil
            videoFormat = nil
            return
        }
        if message.isExHeader {
            // IsExHeader for Enhancing RTMP, FLV
            switch message.packetType {
            case RTMPVideoPacketType.sequenceStart.rawValue:
                av1Configuration = message.videoFourCC == .av1 ? AV1DecoderConfigurationRecord(data: Data(message.payload.dropFirst(5))) : nil
                if let codec = message.videoFourCC, codec == .vp8 || codec == .vp9,
                   let record = VPDecoderConfigurationRecord(data: Data(message.payload.dropFirst(5))) {
                    vpxConfiguration = (codec, record)
                } else { vpxConfiguration = nil }
                videoFormat = message.makeFormatDescription()
            case RTMPVideoPacketType.codedFrames.rawValue, RTMPVideoPacketType.codedFramesX.rawValue:
                if message.videoFourCC == .av1, videoFormat == nil {
                    videoFormat = av1Configuration?.makeFormatDescription(inBand: Data(message.payload.dropFirst(5)))
                }
                if let configuration = vpxConfiguration, configuration.codec == message.videoFourCC,
                   message.payload[0] >> 4 & 7 == RTMPFrameType.key.rawValue {
                    videoFormat = configuration.record.makeFormatDescription(codec: configuration.codec,
                        inBand: Data(message.payload.dropFirst(5)))
                }
                await incoming.append(message, presentationTimeStamp: timestamp, formatDesciption: videoFormat)
            case RTMPVideoPacketType.sequenceEnd.rawValue:
                av1Configuration = nil
                vpxConfiguration = nil
                videoFormat = nil
            default:
                break
            }
        } else {
            switch message.packetType {
            case RTMPAVCPacketType.seq.rawValue:
                av1Configuration = nil
                vpxConfiguration = nil
                videoFormat = message.makeFormatDescription()
            case RTMPAVCPacketType.nal.rawValue:
                await incoming.append(message, presentationTimeStamp: timestamp, formatDesciption: videoFormat)
            default:
                break
            }
        }
    }

    /// Creates flv metadata for a stream.
    private func makeMetadata() -> AMFObject {
        // https://github.com/shogo4405/HaishinKit.swift/issues/1410
        var metadata: AMFObject = ["duration": 0]
        if outgoing.videoInputFormat != nil {
            metadata["width"] = outgoing.videoSettings.videoSize.width
            metadata["height"] = outgoing.videoSettings.videoSize.height
            if let codec = outgoing.videoSettings.codec, [.av1, .vp8, .vp9].contains(codec) {
                metadata["videocodecid"] = Int(codec.rawValue)
            } else { metadata["videocodecid"] = outgoing.videoSettings.format.codecid }
            metadata["videodatarate"] = outgoing.videoSettings.bitRate / 1000
            if let expectedFrameRate = outgoing.videoSettings.expectedFrameRate {
                metadata["framerate"] = expectedFrameRate
            }
        }
        if let audioFormat = outgoing.audioInputFormat?.audioStreamBasicDescription {
            metadata["audiocodecid"] = outgoing.audioSettings.format.codecid
            metadata["audiodatarate"] = outgoing.audioSettings.bitRate / 1000
            metadata["audiosamplerate"] = outgoing.audioSettings.format.makeSampleRate(
                audioFormat.mSampleRate,
                output: outgoing.audioSettings.sampleRate
            )
        }
        return metadata
    }
}

extension RTMPStream: _Stream {
    public func setAudioSettings(_ audioSettings: AudioCodecSettings) throws {
        guard Self.supportedAudioCodecs.contains(audioSettings.format) else {
            throw Error.unsupportedCodec
        }
        outgoing.audioSettings = audioSettings
    }

    /// Applies video settings after validating RTMP's publishing formats and codec strategy setup.
    /// - Parameter videoSettings: Replacement settings; RTMP publishing supports H.264, HEVC, and registered AV1/VP8/VP9 encoders.
    /// - Throws: `Error.unsupportedCodec` for a transport-incompatible selection, or a registered factory's setup/update error.
    /// Register optional factories before creating the connection so its default capabilities include their encoding and decoding support.
    public func setVideoSettings(_ videoSettings: VideoCodecSettings) throws {
        if let codec = videoSettings.codec, !Set<VideoCodecType>([.h264, .hevc, .av1, .vp8, .vp9]).contains(codec) {
            throw Error.unsupportedCodec
        }
        guard Self.supportedVideoCodecs.contains(videoSettings.format) else {
            throw Error.unsupportedCodec
        }
        try outgoing.setVideoSettings(videoSettings)
    }

    /// Queues captured video for preview and encoding or compressed video for publishing.
    ///
    /// Submit in order from a synchronous callback. Direct input shares the mixer
    /// FIFO and bypasses its video limit. Wait for publishing to start before
    /// supplying compressed video. Stop submitting input before closing.
    /// AV1 requires `av1C`. VP8/VP9 require a version-1 `vpcC` format-description atom.
    /// Optional AOM/VPX encoders supply these. These codecs use increasing presentation timestamps.
    /// - Parameter sampleBuffer: An owned video sample. Processing is asynchronous.
    ///   Keep the sample and its backing storage read-only while retained.
    nonisolated public func append(_ sampleBuffer: CMSampleBuffer) {
        input.appendDirect(.video(sampleBuffer))
    }

    package func process(_ sampleBuffer: CMSampleBuffer) {
        switch sampleBuffer.formatDescription?.mediaType {
        case .video:
            if sampleBuffer.formatDescription?.isCompressed == true {
                guard readyState == .publishing else { return }
                do {
                    let codec = sampleBuffer.formatDescription.map { VideoCodecType(rawValue: $0.mediaSubType.rawValue) }
                    let usesPresentationTime = codec.map { [.av1, .vp8, .vp9].contains($0) } == true
                    if usesPresentationTime {
                        guard sampleBuffer.formatDescription?.configurationBox != nil else {
                            logger.warn("Video sample is ignored because its codec configuration is missing or invalid.")
                            return
                        }
                    }
                    let decodeTimeStamp = !usesPresentationTime && sampleBuffer.decodeTimeStamp.isValid ? sampleBuffer.decodeTimeStamp : sampleBuffer.presentationTimeStamp
                    let timedelta = try videoTimestamp.update(decodeTimeStamp)
                    frameCount &+= 1
                    videoFormat = sampleBuffer.formatDescription
                    guard let message = RTMPVideoMessage(streamId: id, timestamp: timedelta, sampleBuffer: sampleBuffer) else {
                        return
                    }
                    doOutput(.one, chunkStreamId: .video, message: message)
                } catch {
                    logger.warn(error)
                }
            } else {
                outgoing.append(sampleBuffer)
                if sampleBuffer.formatDescription?.isCompressed == false {
                    outputs.forEach {
                        switch sampleBuffer.formatDescription?.mediaType {
                        case .audio:
                            if audioSampleAccess {
                                $0.stream(self, didOutput: sampleBuffer)
                            }
                        case .video:
                            if videoSampleAccess || ($0 is View) {
                                $0.stream(self, didOutput: sampleBuffer)
                            }
                        default:
                            $0.stream(self, didOutput: sampleBuffer)
                        }
                    }
                }
            }
        default:
            break
        }
    }

    /// Queues audio for preview or publishing in the same FIFO as video.
    ///
    /// Submit in order. Processing is asynchronous. Wait for publishing to start
    /// before submitting compressed packets and stop submitting before closing.
    /// - Parameters:
    ///   - audioBuffer: Owned PCM or one compressed audio packet. Keep the data
    ///     and packet descriptions read-only while retained by the stream or outputs.
    ///   - when: The packet's increasing host or sample time.
    nonisolated public func append(_ audioBuffer: AVAudioBuffer, when: AVAudioTime) {
        input.appendDirect(.audio(audioBuffer, when))
    }

    package func process(_ audioBuffer: AVAudioBuffer, when: AVAudioTime) {
        switch audioBuffer {
        case let audioBuffer as AVAudioCompressedBuffer:
            guard readyState == .publishing else { return }
            do {
                let timedelta = try audioTimestamp.update(when)
                audioFormat = audioBuffer.format
                guard let message = RTMPAudioMessage(streamId: id, timestamp: timedelta, audioBuffer: audioBuffer) else {
                    return
                }
                doOutput(.one, chunkStreamId: .audio, message: message)
            } catch {
                logger.warn(error)
            }
        default:
            outgoing.append(audioBuffer, when: when)
            if audioBuffer is AVAudioPCMBuffer && audioSampleAccess {
                outputs.forEach { $0.stream(self, didOutput: audioBuffer, when: when) }
            }
        }
    }

    public func dispatch(_ event: NetworkMonitorEvent) async {
        await bitRateStrategy?.adjustBitrate(event, stream: self)
        let now = streamMonotonicTime()
        if case .reset = event {
            currentFPS = 0
            info.clear()
        } else {
            if let previous = frameSampleTime, now > previous {
                let fps = Double(frameCount) * 1_000_000_000 / Double(now - previous)
                currentFPS = UInt16(min(Double(UInt16.max), fps))
            } else { currentFPS = 0 }
            info.update(time: now)
        }
        frameSampleTime = now
        frameCount = 0
    }
}

extension RTMPStream: MediaMixerOutput {
    // MARK: MediaMixerOutput
    /// Selects the mixer output for a media type.
    /// - Parameters:
    ///   - id: Use `UInt8.max` for mixed output or `nil` to disable delivery. Source IDs select video only.
    ///   - mediaType: Audio or video. Other media types are ignored.
    public func selectTrack(_ id: UInt8?, mediaType: CMFormatDescription.MediaType) {
        trackSelection.selectTrack(id, mediaType: mediaType)
    }
    /// Queues a mixer frame for preview and, while publishing, encoding.
    /// - Parameters:
    ///   - mixer: The source mixer.
    ///   - sampleBuffer: A frame whose backing storage stays read-only after submission.
    nonisolated public func mixer(_ mixer: MediaMixer, didOutput sampleBuffer: CMSampleBuffer) {
        input.append(.video(sampleBuffer))
    }

    /// Queues mixer audio in the same FIFO as video.
    /// - Parameters:
    ///   - mixer: The source mixer.
    ///   - buffer: PCM whose backing storage stays read-only after submission.
    ///   - when: The audio timestamp.
    nonisolated public func mixer(_ mixer: MediaMixer, didOutput buffer: AVAudioPCMBuffer, when: AVAudioTime) {
        input.append(.audio(buffer, when))
    }
}
