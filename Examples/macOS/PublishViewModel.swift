import AVFoundation
import Combine
import HaishinKit
import MCPHaishinKit
import RTCHaishinKit
import RTMPHaishinKit
import SRTHaishinKit
import SwiftUI

struct PublishEncodingSettings {
    static let rtmpAudioFormats: [AudioCodecSettings.Format] = [.aac, .opus]
    var videoBitRate = 2_500_000
    var audioBitRate = 64_000
    var resolution: OutputResolution = .hd720
    var codec: OutputVideoCodec = .h264
    var frameRate: FPS = .fps30
    var useHardwareEncoder = true
    var audioFormat: AudioCodecSettings.Format = .aac
    var bitRateMode: VideoCodecSettings.BitRateMode = .average
    var lowLatency = true
    var rtmpAudioFormat: AudioCodecSettings.Format {
        get { Self.rtmpAudioFormats.contains(audioFormat) ? audioFormat : .aac }
        set { audioFormat = newValue }
    }
}

@MainActor
final class PublishDestination: ObservableObject, Identifiable {
    let id = UUID()
    @Published var server = ""
    @Published var displayName = ""
    @Published var streamKey = ""
    @Published var encoding = PublishEncodingSettings()
    @Published fileprivate(set) var state: StreamSessionReadyState = .closed
    @Published fileprivate(set) var issue: String?
    @Published fileprivate(set) var networkReport: NetworkMonitorReport?
    @Published fileprivate(set) var networkReportObservedAt: TimeInterval?
    var telemetryGeneration: UUID { attempt }
    @Published fileprivate(set) var measuredFPS: UInt16?
    @Published fileprivate(set) var activeEncodingDescription: String?
    let history = ConnectionHistoryModel()
    fileprivate var session: (any StreamSession)?
    fileprivate var operation: Task<Void, Never>?
    fileprivate var monitor: Task<Void, Never>?
    fileprivate var attempt = UUID()
    fileprivate var endpoint: URL?
    var isActive: Bool { state != .closed }
    // Expose only the protocol; endpoint credentials remain internal.
    var protocolScheme: String? {
        if isActive, let scheme = endpoint?.scheme { return scheme.lowercased() }
        return URLComponents(string: server.trimmingCharacters(in: .whitespacesAndNewlines))?.scheme?.lowercased()
    }
}

@MainActor
final class PublishViewModel: ObservableObject {
    enum Source: String, CaseIterable { case camera, testSignal = "test_signal" }
    @Published private(set) var source: Source = .camera
    @Published private(set) var isRecordingSignal = false
    let mcpFrames = FrameCapture()
    var mcpURL: URL?
    var mcpConfiguration: HTTPSessionConfiguration?
    private let signal = ExampleTestSignal()
    let recording = MacRecordingController()
    let captureDevices = MacCaptureDevices()
    @Published private(set) var configuredAudioTracks: Set<UInt8> = []
    var canRecordAudio: Bool { source == .testSignal ? sourceIsRunning : !configuredAudioTracks.isEmpty }
    private let recorder = StreamRecorder()
    private var inputConfigurationTask: Task<Void, Never>?
    @Published private(set) var inputsAreUpdating = false
    private var inputConfigurationRevision = 0
    private var monitoringTask: Task<Void, Never>?
    private var recordingBusy = false
    private var recordingWaiters: [CheckedContinuation<Void, Never>] = []
    private var sourceIsRunning = false
    private var sourceBusy = false
    private var lifecycleRevision = 0
    private var candidateRecording: URL?
    private(set) var signalRecording: URL?

    func prepareMcpTestSource() { if !hasActiveDestinations { source = .testSignal } }

    func setSource(_ source: Source, preference: PreferenceViewModel) async throws {
        guard !recording.isActive, !sourceBusy, !recordingBusy, !hasActiveDestinations, !isRecordingSignal else { throw CocoaError(.validationMissingMandatoryProperty) }
        sourceBusy = true; defer { sourceBusy = false }
        screenCapture.isEnabled = false
        stopRunning()
        let operation = lifecycleRevision
        await shutdownTask?.value
        guard operation == lifecycleRevision, !Task.isCancelled else { throw CancellationError() }
        self.source = source
        startRunning(preference)
        await startupTask?.value
    }

    func recordSignal(start: Bool) async throws {
        guard !recording.isActive, !recordingBusy, (!start || sourceIsRunning), source == .testSignal, !captureIsStarting else { throw CocoaError(.validationMissingMandatoryProperty) }
        let operation = lifecycleRevision
        recordingBusy = true
        defer {
            recordingBusy = false
            let waiters = recordingWaiters; recordingWaiters.removeAll()
            waiters.forEach { $0.resume() }
        }
        if start {
            guard !isRecordingSignal else { throw CocoaError(.validationMultipleErrors) }
            let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mp4")
            candidateRecording = url
            do { try await recorder.startRecording(url, settings: [
                .audio: [AVFormatIDKey: Int(kAudioFormatMPEG4AAC), AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 2],
                .video: [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 1280, AVVideoHeightKey: 720,
                    AVVideoCompressionPropertiesKey: [AVVideoProfileLevelKey: AVVideoProfileLevelH264BaselineAutoLevel,
                        AVVideoAllowFrameReorderingKey: false, AVVideoAverageBitRateKey: 3_000_000, AVVideoMaxKeyFrameIntervalDurationKey: 2] as [String: any Sendable]]
            ])
                guard operation == lifecycleRevision, !Task.isCancelled else { throw CancellationError() }
                await mixer.addOutput(recorder)
                guard operation == lifecycleRevision, !Task.isCancelled else { throw CancellationError() }
                isRecordingSignal = true
            } catch {
                await mixer.removeOutput(recorder)
                if await recorder.isRecording { _ = try? await recorder.stopRecording() }
                try? FileManager.default.removeItem(at: url); candidateRecording = nil; throw error
            }
        } else {
            guard isRecordingSignal else { throw CocoaError(.validationMultipleErrors) }
            defer { isRecordingSignal = false }
            await mixer.removeOutput(recorder)
            let url: URL
            do { url = try await recorder.stopRecording() }
            catch { if let candidateRecording { try? FileManager.default.removeItem(at: candidateRecording) }; candidateRecording = nil; throw error }
            if let previous = signalRecording { try? FileManager.default.removeItem(at: previous) }
            signalRecording = url; candidateRecording = nil
        }
    }

    private func waitForRecordingOperation() async {
        guard recordingBusy else { return }
        await withCheckedContinuation { recordingWaiters.append($0) }
    }

    @Published private(set) var mixerDynamicRangeMode: DynamicRangeMode = .sdr
    @Published private(set) var isChangingDynamicRange = false
    @Published private(set) var dynamicRangeIssue: String?
    @Published private(set) var captureIsStarting = true
    @Published private(set) var captureIssue: String?
    @Published var mixerFPS: FPS = .fps30
    @Published var currentFPS: FPS = .fps30
    @Published var visualEffectItem: VideoEffectItem = .none
    @Published private(set) var error: Error?
    @Published var isShowError = false
    @Published private(set) var isTorchEnabled = false
    private(set) var mixer = MediaMixer(captureSessionMode: .multi, multiTrackAudioMixingEnabled: true)
    lazy var screenCapture = ScreenCaptureSource(mixer: mixer)
    lazy var sceneEditor = SceneEditorModel(mixer: mixer)
    @Published private(set) var destinations: [PublishDestination] = [PublishDestination()]
    private var destinationObservers: [AnyCancellable] = []
    private var seededPreferences = false
    private var startupTask: Task<Void, Never>?
    private var shutdownTask: Task<Void, Never>?
    private var isShuttingDown = false

    init() { observeDestinations() }

    private func observeDestinations() {
        destinationObservers = destinations.map { destination in
            destination.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
        }
    }

    @discardableResult func addDestination() -> PublishDestination {
        let destination = PublishDestination()
        destination.encoding = destinations.last?.encoding ?? PublishEncodingSettings()
        destinations.append(destination)
        observeDestinations()
        return destination
    }

    func removeDestination(_ destination: PublishDestination) {
        guard destinations.count > 1, !destination.isActive else { return }
        if destinations.first?.id == destination.id {
            mcpURL = nil
            mcpConfiguration = nil
        }
        destinations.removeAll { $0.id == destination.id }
        observeDestinations()
    }

    @discardableResult func applyPublishingPreset(_ url: URL) -> Bool {
        let destination = destinations[0]
        guard !destination.isActive, Self.validPublishingEndpoint(url) else { return false }
        destination.server = url.absoluteString
        // An explicit endpoint replacement must not keep a hidden override for the old target.
        mcpURL = nil
        mcpConfiguration = nil
        return true
    }

    // The existing MCP tools and quality comparison target the first listed output.
    var readyState: StreamSessionReadyState { destinations[0].state }
    var isBusy: Bool { readyState == .connecting || readyState == .closing }
    var videoBitRate: Int { destinations[0].encoding.videoBitRate }
    var hasActiveDestinations: Bool { destinations.contains { $0.isActive } }
    var overallReadyState: StreamSessionReadyState {
        let states = destinations.map(\.state)
        if states.contains(.open) { return .open }
        if states.contains(.connecting) { return .connecting }
        if states.contains(.closing) { return .closing }
        return .closed
    }

    private var currentPosition: AVCaptureDevice.Position = .back
    let preview = PreviewController()

    func encodingConfigurationIssue(for destination: PublishDestination) -> String? {
        guard mixerDynamicRangeMode != destination.encoding.codec.dynamicRangeMode else { return nil }
        return mixerDynamicRangeMode == .hdr
            ? String(localized: "Select HEVC Main10 (HDR), or turn off Mixer HDR before publishing.")
            : String(localized: "Turn on Mixer HDR to publish with HEVC Main10 (HDR).")
    }

    func setMixerDynamicRangeMode(_ mode: DynamicRangeMode) {
        guard !recording.isActive, !hasActiveDestinations, !captureIsStarting, !isChangingDynamicRange else { return }
        isChangingDynamicRange = true
        dynamicRangeIssue = nil
        Task {
            defer { isChangingDynamicRange = false }
            do {
                try await mixer.setDynamicRangeMode(mode)
                mixerDynamicRangeMode = await mixer.dynamicRangeMode
                preview.dynamicRangeMode = mixerDynamicRangeMode
            } catch {
                dynamicRangeIssue = String(localized: "Couldn't change Mixer HDR: \(error.localizedDescription)")
            }
        }
    }

    private enum PublishingDestinationError: LocalizedError {
        case duplicate, invalidEndpoint, incompatibleVideo
        var errorDescription: String? {
            switch self {
            case .duplicate: String(localized: "Another output already uses this endpoint.")
            case .invalidEndpoint: String(localized: "Use RTMP/RTMPS with a key, a complete SRT caller URL, or a complete HTTP/HTTPS WHIP URL. WHIP authentication is not configured by this sample.")
            case .incompatibleVideo: String(localized: "SRT requires H.264 or HEVC. WHIP requires H.264 in this sample. Select a compatible video codec before publishing.")
            }
        }
    }

    func startPublishing(_ preference: PreferenceViewModel, endpoint: URL? = nil, configuration: HTTPSessionConfiguration? = nil) {
        startPublishing(destinations[0], endpoint: endpoint, configuration: configuration)
    }

    func stopPublishing() { stopPublishing(destinations[0]) }

    func startPublishing(_ destination: PublishDestination, endpoint: URL? = nil, configuration: HTTPSessionConfiguration? = nil) {
        guard destinations.contains(where: { $0.id == destination.id }), !isShuttingDown, sourceIsRunning,
              !captureIsStarting, !inputsAreUpdating, !isChangingDynamicRange, !destination.isActive else { return }
        if let issue = encodingConfigurationIssue(for: destination) { destination.issue = issue; return }
        guard let url = endpoint ?? Self.additionalPublishingURL(server: destination.server, key: destination.streamKey),
              Self.validPublishingEndpoint(url) else {
            destination.issue = PublishingDestinationError.invalidEndpoint.localizedDescription
            return
        }
        guard !destinations.contains(where: { $0.id != destination.id && $0.isActive && Self.samePublishingEndpoint(url, $0.endpoint) }) else {
            destination.issue = PublishingDestinationError.duplicate.localizedDescription
            return
        }
        let encoding = destination.encoding
        let attempt = UUID()
        destination.attempt = attempt
        destination.endpoint = url
        destination.issue = nil
        destination.state = .connecting
        destination.operation = Task { [self] in
            do {
                try await makeSession(destination, endpoint: url, encoding: encoding, configuration: configuration)
                try Task.checkCancellation()
                guard let session = destination.session else { throw StreamSessionBuilderFactory.Error.notFound }
                await destination.history.watch(session, protocolName: destination.protocolScheme?.uppercased() ?? "RTMP", mixer: mixer)
                try Task.checkCancellation()
                try await session.connect { [weak self, weak destination] in
                    Task { @MainActor in
                        guard let self, let destination else { return }
                        self.disconnected(destination, attempt: attempt)
                    }
                }
                try await Self.waitUntilConnected(session)
                try Task.checkCancellation()
                guard destination.attempt == attempt else { throw CancellationError() }
                destination.state = .open
                destination.monitor = Task { [weak self, weak destination] in
                    while !Task.isCancelled {
                        try? await Task.sleep(for: .milliseconds(500))
                        guard !Task.isCancelled, let self, let destination else { return }
                        let snapshot = await self.destinationTelemetry[destination.id]?.snapshot()
                        guard !Task.isCancelled, destination.attempt == attempt else { return }
                        destination.networkReport = snapshot?.0
                        destination.networkReportObservedAt = snapshot?.1
                        if let stream = await session.stream as? RTMPStream { destination.measuredFPS = await stream.currentFPS }
                        if await !session.connected {
                            self.disconnected(destination, attempt: attempt)
                            return
                        }
                    }
                }
            } catch {
                guard !Task.isCancelled else { return }
                destination.issue = (error as? PublishingDestinationError)?.localizedDescription ?? String(localized: "Couldn't publish this output. Check its URL and encoder settings.")
                await closeDestination(destination)
            }
        }
    }

    var canStartPublishing: Bool { !isShuttingDown && sourceIsRunning && !captureIsStarting && !inputsAreUpdating && !isChangingDynamicRange }

    func stopPublishing(_ destination: PublishDestination) {
        guard destination.state == .open else { return }
        destination.attempt = UUID()
        destination.monitor?.cancel()
        let connection = destination.operation
        connection?.cancel()
        destination.state = .closing
        destination.operation = Task {
            await connection?.value
            await closeDestination(destination)
        }
    }

    func stopAllPublishing() { destinations.forEach { stopPublishing($0) } }

    private static func waitUntilConnected(_ session: any StreamSession) async throws {
        for _ in 0..<100 {
            try Task.checkCancellation()
            if await session.connected { return }
            try await Task.sleep(for: .milliseconds(100))
        }
        throw URLError(.timedOut)
    }

    private func disconnected(_ destination: PublishDestination, attempt: UUID) {
        guard destination.attempt == attempt, !isShuttingDown, destination.state == .open else { return }
        destination.attempt = UUID()
        destination.issue = String(localized: "This output disconnected.")
        destination.monitor?.cancel()
        destination.state = .closing
        let connection = destination.operation
        destination.operation = Task {
            await connection?.value
            await closeDestination(destination)
        }
    }

    private func closeDestination(_ destination: PublishDestination) async {
        destination.attempt = UUID()
        destination.monitor?.cancel()
        if let session = destination.session {
            destination.session = nil
            await mixer.removeOutput(session.stream)
            try? await session.close()
            await destination.history.stop()
        }
        destinationTelemetry.removeValue(forKey: destination.id)
        destination.endpoint = nil
        destination.networkReport = nil
        destination.networkReportObservedAt = nil
        destination.measuredFPS = nil
        destination.activeEncodingDescription = nil
        destination.state = .closed
    }

    private func makeSession(_ destination: PublishDestination, endpoint: URL, encoding: PublishEncodingSettings, configuration: HTTPSessionConfiguration? = nil) async throws {
        guard let session = try await StreamSessionBuilderFactory.shared.make(endpoint).setMode(.publish).setConfiguration(configuration).build() else {
            throw StreamSessionBuilderFactory.Error.notFound
        }
        destination.session = session
        await session.setMaxRetryCount(0)
        destination.activeEncodingDescription = try await configureOutput(session.stream, encoding: encoding)
        try Task.checkCancellation()
        await mixer.addOutput(session.stream)
        try Task.checkCancellation()
        let telemetry = PublishTelemetry()
        await session.stream.setBitRateStrategy(telemetry)
        // Telemetry and transport status share one per-output monitor, created after connect.
        destinationTelemetry[destination.id] = telemetry
    }

    private var destinationTelemetry: [UUID: PublishTelemetry] = [:]

    private func configureOutput(_ stream: any StreamConvertible, encoding: PublishEncodingSettings) async throws -> String {
        let outputCodec = encoding.codec
        let isSRT = stream is SRTStream
        let isWHIP = stream is RTCStream
        guard (!isSRT || outputCodec.softwareCodec == .system), (!isWHIP || outputCodec == .h264) else {
            throw PublishingDestinationError.incompatibleVideo
        }
        if let stream = stream as? SRTStream {
            // Wait for both formats only when this source supplies audio.
            await stream.setExpectedMedias(source == .testSignal || !configuredAudioTracks.isEmpty ? [.audio, .video] : [.video])
        }
        let isTestSignal = source == .testSignal
        let audioBitRate = encoding.audioBitRate
        let videoBitRate = encoding.videoBitRate
        let outputResolution = encoding.resolution
        let frameRate = encoding.frameRate.frameRate
        let useHardwareEncoder = encoding.useHardwareEncoder
        var audio = await stream.audioSettings
        audio.format = encoding.rtmpAudioFormat
        if isWHIP { audio.format = .opus }
        else if isSRT { audio.format = .aac }
        audio.bitRate = audioBitRate
        if isTestSignal {
            audio.downmix = false
            audio.channelMap = [0, 1]
        }
        try await stream.setAudioSettings(audio)

        var video = await stream.videoSettings
        video.bitRateMode = encoding.bitRateMode
        video.isLowLatencyRateControlEnabled = encoding.lowLatency
        video.bitRate = videoBitRate
        video.videoSize = outputResolution.size
        video.profileLevel = outputCodec.profileLevel
        if (isTestSignal || isWHIP) && outputCodec == .h264 {
            video.profileLevel = AVVideoProfileLevelH264BaselineAutoLevel
            video.allowFrameReordering = false
        }
        video.expectedFrameRate = frameRate
        video.frameInterval = (1 / frameRate) - 0.001
        video.isHardwareAcceleratedEnabled = useHardwareEncoder
        outputCodec.softwareCodec.apply(to: &video)
        try await stream.setVideoSettings(video)
        return "\(outputResolution.rawValue) · \(outputCodec.rawValue) · \(String(describing: audio.format).uppercased()) \(audio.bitRate / 1000) kbps"
    }

    static func usesStreamKey(_ server: String) -> Bool {
        ["rtmp", "rtmps"].contains(URLComponents(string: server.trimmingCharacters(in: .whitespacesAndNewlines))?.scheme?.lowercased() ?? "")
    }

    private static func srtOptions(_ url: URL) -> [String: String] {
        // Keep validation and identity aligned with SRTSocketURL's raw option parser.
        var options: [String: String] = [:]
        let parts = url.absoluteString.split(separator: "?")
        if parts.count > 1 {
            for item in parts[1].split(separator: "&") {
                let pair = item.split(separator: "=", maxSplits: 1)
                if pair.count == 2 { options[String(pair[0])] = String(pair[1]) }
            }
        }
        return options
    }

    static func validPublishingEndpoint(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), let host = url.host, !host.isEmpty,
              url.fragment == nil else { return false }
        if let port = url.port, !(1...65535).contains(port) { return false }
        switch scheme {
        case "rtmp", "rtmps": return true
        case "srt":
            // The SDK parser needs a nonempty component after its raw question-mark split.
            guard !url.absoluteString.contains("?") || url.absoluteString.split(separator: "?").count > 1 else { return false }
            // Match SRTSocketURL's raw parser: it does not percent-decode query options.
            // Decoded URLComponents queryItems can disagree about listener/rendezvous mode.
            let options = srtOptions(url)
            if let mode = options["mode"] { return ["caller", "client"].contains(mode) }
            return options["adapter"] == nil
        case "http", "https": return url.user == nil && url.password == nil
        default: return false
        }
    }

    static func samePublishingEndpoint(_ first: URL?, _ second: URL?) -> Bool {
        guard let first, let second else { return false }
        if first.scheme?.lowercased() == "srt", second.scheme?.lowercased() == "srt" {
            // Caller paths and socket-tuning options do not select a different publisher resource.
            return first.host?.lowercased() == second.host?.lowercased()
                && (first.port ?? 9710) == (second.port ?? 9710)
                && srtOptions(first)["streamid"] == srtOptions(second)["streamid"]
        }
        let protocols = ["rtmp", "rtmps"]
        guard protocols.contains(first.scheme?.lowercased() ?? ""), protocols.contains(second.scheme?.lowercased() ?? "") else {
            func normalized(_ url: URL) -> URL? {
                guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
                parts.scheme = parts.scheme?.lowercased()
                parts.host = parts.host?.lowercased()
                // Preserve resource paths and raw queries; normalize only unambiguous authority aliases.
                if parts.port == nil { parts.port = ["http": 80, "https": 443, "srt": 9710][parts.scheme ?? ""] }
                return parts.url
            }
            return normalized(first) == normalized(second)
        }
        func identity(_ url: URL) -> [String?] {
            let scheme = url.scheme?.lowercased() ?? ""
            // Match RTMPConnection's host/port and RTMPURL's application/stream name.
            return [scheme, url.host?.lowercased(), String(url.port ?? (scheme == "rtmps" ? RTMPConnection.defaultSecurePort : RTMPConnection.defaultPort)),
                    url.pathComponents.dropFirst().first ?? "", url.pathComponents.dropFirst(2).joined(separator: "/"),
                    URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedQuery, url.user, url.password]
        }
        return identity(first) == identity(second)
    }

    static func additionalPublishingURL(server: String, key: String) -> URL? {
        guard var components = URLComponents(string: server.trimmingCharacters(in: .whitespacesAndNewlines)),
              let scheme = components.scheme?.lowercased() else { return nil }
        components.scheme = scheme
        if scheme == "srt", let query = components.percentEncodedQuery, query.allSatisfy({ $0 == "?" }) {
            components.percentEncodedQuery = nil
        }
        guard let normalized = components.string else { return nil }
        let url: URL?
        if usesStreamKey(normalized) {
            while components.percentEncodedPath.hasSuffix("/") { components.percentEncodedPath.removeLast() }
            let key = key.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !key.trimmingCharacters(in: CharacterSet(charactersIn: "/")).isEmpty else { return nil }
            url = PreferenceViewModel.makeURL(uri: components.string ?? normalized, streamName: key)
        } else { url = components.url }
        guard let url, validPublishingEndpoint(url) else { return nil }
        return url
    }

    func startRunning(_ preference: PreferenceViewModel) {
        isShuttingDown = false
        if !seededPreferences {
            seededPreferences = true
            destinations[0].server = preference.uri
            destinations[0].streamKey = preference.streamName
            destinations[0].encoding.audioFormat = preference.audioFormat
            destinations[0].encoding.bitRateMode = preference.bitRateMode
            destinations[0].encoding.lowLatency = preference.isLowLatencyRateControlEnabled
        }
        captureDevices.start()
        screenCapture.reservedTracks = Set(captureDevices.videoInputs.map(\.id))
        lifecycleRevision += 1
        let operation = lifecycleRevision
        let previousShutdown = shutdownTask
        startupTask = Task {
            await previousShutdown?.value
            guard !Task.isCancelled, operation == lifecycleRevision else { return }
            captureIsStarting = true
            await mixer.setAudioMixerSettings(AudioMixerSettings(sampleRate: 48_000, channels: 2))
            defer { captureIsStarting = false }
            if source == .testSignal {
                screenCapture.isEnabled = false
                let screen = await mixer.screen
                await Task { @ScreenActor in
                    for child in ScreenObjectSnapshotFactory().make(screen).children { screen.removeChild(screen.findById(child.id)) }
                    try? screen.addChild(VideoScreenObject())
                    screen.size = CGSize(width: 1280, height: 720)
                }.value
                var settings = await mixer.videoMixerSettings
                settings.mode = .offscreen
                await mixer.setVideoMixerSettings(settings)
                await mixer.startRunning()
                try? await mixer.setFrameRate(30)
                await mixer.addOutput(preview)
                mcpFrames.activate()
                await mixer.addOutput(mcpFrames)
                try? signal.start(mixer: mixer)
                guard !Task.isCancelled, operation == lifecycleRevision else { return }
                sourceIsRunning = true
                captureIssue = nil
                return
            }
            screenCapture.isEnabled = true
            captureIssue = await MacCaptureCoordinator.shared.activate(mixer, frameRate: currentFPS.frameRate, useAudioEngine: preference.audioCaptureMode == .audioEngine, microphoneEnabled: captureDevices.audioID != MacCaptureDevices.none, videoDeviceID: captureDevices.videoID, audioDeviceID: captureDevices.audioID, additionalVideos: captureDevices.additionalVideos, additionalAudios: captureDevices.additionalAudios)
            let audioTracks = await MacCaptureCoordinator.shared.configuredAudioTracks(mixer)
            guard !Task.isCancelled, operation == lifecycleRevision else { return }
            configuredAudioTracks = audioTracks
            await configureCaptureFrameRate(currentFPS.frameRate)
            try? await mixer.setFrameRate(mixerFPS.frameRate)
            await mixer.addOutput(preview)
            mcpFrames.activate()
                await mixer.addOutput(mcpFrames)
            await sceneEditor.start()
            guard !Task.isCancelled, operation == lifecycleRevision else { return }
            sourceIsRunning = true
        }
    }

    var canRecordPreview: Bool { sourceIsRunning && !captureIsStarting && !inputsAreUpdating && !isChangingDynamicRange && !isRecordingSignal && !recordingBusy && !sourceBusy }

    func startPreviewRecording(includeAudio: Bool) async {
        guard canRecordPreview else { return }
        let operation = lifecycleRevision
        let size = await mixer.screen.size
        guard operation == lifecycleRevision, canRecordPreview else { return }
        recording.start(mixer: mixer, size: size, audio: includeAudio && canRecordAudio, dynamicRange: mixerDynamicRangeMode)
    }

    func selectVideoInput(_ id: String, preference: PreferenceViewModel) async {
        guard !recording.isActive else { return }
        captureDevices.selectVideo(id)
        if id != MacCaptureDevices.none, AVCaptureDevice.authorizationStatus(for: .video) == .notDetermined {
            _ = await AVCaptureDevice.requestAccess(for: .video)
        }
        captureDevices.refresh()
        updateCaptureInputs(preference)
    }

    func selectAudioInput(_ id: String, preference: PreferenceViewModel) async {
        guard !recording.isActive else { return }
        captureDevices.selectAudio(id)
        if id != MacCaptureDevices.none, AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined {
            _ = await AVCaptureDevice.requestAccess(for: .audio)
        }
        captureDevices.refresh()
        updateCaptureInputs(preference)
    }

    func selectAdditionalInput(_ id: String?, track: UInt8, type: AVMediaType, preference: PreferenceViewModel) async {
        guard !recording.isActive else { return }
        var inputs = type == .video ? captureDevices.additionalVideos : captureDevices.additionalAudios
        if let id { inputs = inputs.map { $0.id == track ? .init(id: track, deviceID: id) : $0 } }
        else { inputs.removeAll { $0.id == track } }
        captureDevices.setAdditional(inputs, type: type)
        if let id, id != MacCaptureDevices.none, AVCaptureDevice.authorizationStatus(for: type) == .notDetermined {
            _ = await AVCaptureDevice.requestAccess(for: type)
        }
        captureDevices.refresh()
        updateCaptureInputs(preference)
    }

    func updateCaptureInputs(_ preference: PreferenceViewModel) {
        screenCapture.reservedTracks = Set(captureDevices.videoInputs.map(\.id))
        guard source == .camera, sourceIsRunning, !captureIsStarting else { return }
        inputConfigurationRevision += 1
        let configurationRevision = inputConfigurationRevision
        inputsAreUpdating = true
        configuredAudioTracks = []
        let previous = inputConfigurationTask
        previous?.cancel()
        let operation = lifecycleRevision
        inputConfigurationTask = Task {
            defer { if configurationRevision == inputConfigurationRevision { inputsAreUpdating = false } }
            await previous?.value
            guard !Task.isCancelled, operation == lifecycleRevision, sourceIsRunning else { return }
            captureIssue = await MacCaptureCoordinator.shared.updateInputs(mixer, frameRate: currentFPS.frameRate,
                useAudioEngine: preference.audioCaptureMode == .audioEngine, microphoneEnabled: captureDevices.audioID != MacCaptureDevices.none,
                videoDeviceID: captureDevices.videoID, audioDeviceID: captureDevices.audioID, configureVideo: true, additionalVideos: captureDevices.additionalVideos, additionalAudios: captureDevices.additionalAudios)
            let audioTracks = await MacCaptureCoordinator.shared.configuredAudioTracks(mixer)
            guard !Task.isCancelled, operation == lifecycleRevision, sourceIsRunning else { return }
            configuredAudioTracks = audioTracks
        }
    }

    func updateMonitoring() {
        monitoringTask?.cancel()
        let operation = lifecycleRevision
        let enabled = captureDevices.monitorAudio
        monitoringTask = Task {
            await startupTask?.value
            guard !Task.isCancelled, operation == lifecycleRevision, sourceIsRunning else { return }
            await mixer.setMonitoringEnabled(enabled)
        }
    }

    func requestCameraAccess(_ preference: PreferenceViewModel) {
        guard !recording.isActive else { return }
        let operation = lifecycleRevision
        Task {
            _ = await AVCaptureDevice.requestAccess(for: .video)
            captureDevices.refresh()
            guard operation == lifecycleRevision, !recording.isActive else { return }
            updateCaptureInputs(preference)
        }
    }

    func openSceneFileWhenReady(_ url: URL) async {
        guard !recording.isActive, source == .camera, !sourceBusy, !isRecordingSignal else { return }
        let operation = lifecycleRevision
        await startupTask?.value
        while (captureIsStarting || sceneEditor.busy) && !Task.isCancelled { try? await Task.sleep(for: .milliseconds(20)) }
        guard !recording.isActive, !Task.isCancelled, source == .camera, !sourceBusy, !isRecordingSignal, operation == lifecycleRevision else { return }
        sceneEditor.openSceneFile(url)
    }

    func stopRunning() {
        isShuttingDown = true
        let outputs = destinations
        outputs.forEach { output in
            output.attempt = UUID(); output.monitor?.cancel(); output.operation?.cancel()
            if output.isActive { output.state = .closing }
        }
        lifecycleRevision += 1
        sourceIsRunning = false
        configuredAudioTracks = []
        inputConfigurationRevision += 1
        inputsAreUpdating = false
        captureDevices.stop()
        inputConfigurationTask?.cancel()
        monitoringTask?.cancel()
        let inputs = inputConfigurationTask
        let monitoring = monitoringTask
        let previousShutdown = shutdownTask
        let stoppingSource = source
        mcpFrames.clear()
        preview.closeFloatingPreview()

        startupTask?.cancel()
        let startup = startupTask
        shutdownTask = Task {
            await previousShutdown?.value
            await startup?.value
            for destination in outputs {
                if let session = destination.session { await mixer.removeOutput(session.stream) }
            }
            let closing = outputs.map { destination in
                Task {
                    await destination.operation?.value
                    await closeDestination(destination)
                }
            }
            await inputs?.value
            await monitoring?.value
            await recording.finish()
            await mixer.setMonitoringEnabled(false)
            signal.stop()
            sourceIsRunning = false
            await waitForRecordingOperation()
            if isRecordingSignal { try? await recordSignal(start: false) }
            await mixer.removeOutput(mcpFrames)
            mcpFrames.clear()
            await mixer.removeOutput(preview)
            if stoppingSource == .camera { await sceneEditor.stop() }
            await screenCapture.stop()
            await MacCaptureCoordinator.shared.deactivate(mixer)
            await mixer.stopRunning()
            for task in closing { await task.value }
        }
    }

    func setVisualEffet(_ videoEffect: VideoEffectItem) {
        sceneEditor.setEffect(videoEffect)
    }

    func setMixerFrameRate(_ fps: Float64) {
        Task {
            do {
                try await mixer.setFrameRate(fps)
            } catch {
                self.error = error
                isShowError = true
            }
        }
    }

    func setFrameRate(_ fps: Float64) {
        Task { await configureCaptureFrameRate(fps) }
    }

    private func configureCaptureFrameRate(_ fps: Float64) async {
        screenCapture.setFrameRate(Int(fps))
        for track in captureDevices.videoInputs.map(\.id) {
            try? await mixer.configuration(video: track) { video in
                do { try video.setFrameRate(fps) }
                catch { logger.error(error) }
            }
        }
    }
}
