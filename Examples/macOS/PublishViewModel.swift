import AVFoundation
import HaishinKit
import MCPHaishinKit
import RTCHaishinKit
import RTMPHaishinKit
import SRTHaishinKit
import SwiftUI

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

    @Published private(set) var isBusy = false
    @Published var videoBitRate = 2_500_000
    @Published var audioBitRate = 64_000
    @Published var outputResolution: OutputResolution = .hd720
    @Published var outputCodec: OutputVideoCodec = .h264
    @Published var useHardwareEncoder = true
    @Published private(set) var mixerDynamicRangeMode: DynamicRangeMode = .sdr
    @Published private(set) var isChangingDynamicRange = false
    @Published private(set) var dynamicRangeIssue: String?
    @Published private(set) var networkReport: NetworkMonitorReport?
    @Published private(set) var measuredFPS: UInt16?
    @Published private(set) var activeEncodingDescription: String?
    @Published private(set) var captureIsStarting = true
    @Published private(set) var captureIssue: String?
    @Published var mixerFPS: FPS = .fps30
    @Published var currentFPS: FPS = .fps30
    @Published var visualEffectItem: VideoEffectItem = .none
    @Published private(set) var error: Error?
    @Published var isShowError = false
    @Published private(set) var isTorchEnabled = false
    @Published private(set) var readyState: StreamSessionReadyState = .closed
    private(set) var mixer = MediaMixer(captureSessionMode: .multi, multiTrackAudioMixingEnabled: true)
    lazy var screenCapture = ScreenCaptureSource(mixer: mixer)
    lazy var sceneEditor = SceneEditorModel(mixer: mixer)
    private var telemetryTask: Task<Void, Never>?
    private var telemetry: PublishTelemetry?
    private var startupTask: Task<Void, Never>?
    private var publishingTask: Task<Void, Never>?
    private var shutdownTask: Task<Void, Never>?
    private var session: (any StreamSession)?
    @Published var additionalServer = ""
    @Published var additionalStreamKey = ""
    @Published private(set) var additionalState: StreamSessionReadyState = .closed
    @Published private(set) var additionalIssue: String?
    private enum PublishingDestinationError: LocalizedError {
        case duplicate, invalidEndpoint, incompatibleVideo

        var errorDescription: String? {
            switch self {
            case .duplicate: String(localized: "The second destination already uses this endpoint.")
            case .invalidEndpoint: String(localized: "Use RTMP/RTMPS with a key, a complete SRT caller URL, or a complete HTTP/HTTPS WHIP URL. WHIP authentication is not configured by this sample.")
            case .incompatibleVideo: String(localized: "SRT requires H.264 or HEVC. WHIP requires H.264 in this sample. Select a compatible video codec before publishing.")
            }
        }
    }

    private var additionalSession: (any StreamSession)?
    private var additionalTask: Task<Void, Never>?
    private var additionalAttempt = UUID()
    private var primaryAttempt = UUID()
    private var primaryMonitor: Task<Void, Never>?
    private var additionalMonitor: Task<Void, Never>?
    private var primaryEndpoint: URL?
    private var additionalEndpoint: URL?
    private var isShuttingDown = false

    var hasActiveDestinations: Bool {
        isBusy || readyState != .closed || additionalState != .closed
    }

    var overallReadyState: StreamSessionReadyState {
        let states = [readyState, additionalState]
        if states.contains(.open) { return .open }
        if states.contains(.connecting) { return .connecting }
        if states.contains(.closing) { return .closing }
        return .closed
    }

    private var currentPosition: AVCaptureDevice.Position = .back
    let preview = PreviewController()

    var encodingConfigurationIssue: String? {
        guard mixerDynamicRangeMode != outputCodec.dynamicRangeMode else { return nil }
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

    func startPublishing(_ preference: PreferenceViewModel, endpoint: URL? = nil, configuration: HTTPSessionConfiguration? = nil) {
        guard !isShuttingDown, sourceIsRunning, !captureIsStarting, !inputsAreUpdating, !isBusy, !isChangingDynamicRange, readyState == .closed, encodingConfigurationIssue == nil else { return }
        let destination = endpoint ?? Self.additionalPublishingURL(server: preference.uri, key: preference.streamName)
        guard let destination, Self.validPublishingEndpoint(destination) else {
            error = PublishingDestinationError.invalidEndpoint
            isShowError = true
            return
        }
        if Self.samePublishingEndpoint(destination, additionalEndpoint) {
            error = PublishingDestinationError.duplicate
            isShowError = true
            return
        }
        let attempt = UUID()
        primaryAttempt = attempt
        primaryEndpoint = destination
        readyState = .connecting
        isBusy = true
        publishingTask = Task { [self] in
            defer { isBusy = false }
            if let session { await mixer.removeOutput(session.stream) }
            telemetryTask?.cancel()
            networkReport = nil
            measuredFPS = nil
            activeEncodingDescription = nil
            session = nil
            guard await makeSession(preference, endpoint: destination, configuration: configuration), let session, !Task.isCancelled else {
                await closePrimarySession()
                return
            }
            do {
                try await session.connect { [weak self] in
                    Task { @MainActor in self?.primaryDisconnected(attempt) }
                }
                try await Self.waitUntilConnected(session)
                guard primaryAttempt == attempt else { throw CancellationError() }
                readyState = .open
                primaryMonitor = Task { [weak self] in
                    while !Task.isCancelled {
                        try? await Task.sleep(for: .milliseconds(500))
                        guard !Task.isCancelled else { return }
                        if await !session.connected {
                            self?.primaryDisconnected(attempt)
                            return
                        }
                    }
                }
            } catch {
                await closePrimarySession()
                guard !Task.isCancelled else { return }
                self.error = error
                self.isShowError = true
                logger.error(error)
            }
        }
    }

    func stopPublishing() {
        guard !isBusy else { return }
        primaryAttempt = UUID()
        primaryMonitor?.cancel()
        readyState = .closing
        isBusy = true
        publishingTask = Task {
            await closePrimarySession()
            isBusy = false
        }
    }

    private static func waitUntilConnected(_ session: any StreamSession) async throws {
        for _ in 0..<100 {
            try Task.checkCancellation()
            if await session.connected { return }
            try await Task.sleep(for: .milliseconds(100))
        }
        throw URLError(.timedOut)
    }

    private func primaryDisconnected(_ attempt: UUID) {
        guard primaryAttempt == attempt, !isShuttingDown, readyState == .open else { return }
        primaryAttempt = UUID()
        primaryMonitor?.cancel()
        readyState = .closing
        error = URLError(.networkConnectionLost)
        isShowError = true
        isBusy = true
        let connection = publishingTask
        publishingTask = Task {
            await connection?.value
            await closePrimarySession()
            isBusy = false
        }
    }

    private func closePrimarySession() async {
        primaryAttempt = UUID()
        primaryMonitor?.cancel()
        telemetryTask?.cancel()
        if let session {
            self.session = nil
            await mixer.removeOutput(session.stream)
            try? await session.close()
        }
        primaryEndpoint = nil
        networkReport = nil
        measuredFPS = nil
        activeEncodingDescription = nil
        readyState = .closed
    }

    func makeSession(_ preference: PreferenceViewModel, endpoint: URL? = nil, configuration: HTTPSessionConfiguration? = nil) async -> Bool {
        // Make session.
        do {
            session = try await StreamSessionBuilderFactory.shared.make(endpoint ?? preference.makeURL())
                .setMode(.publish)
                .setConfiguration(configuration)
                .build()
            guard let session else {
                return false
            }
            await session.setMaxRetryCount(0)
            activeEncodingDescription = try await configureOutput(session.stream, preference: preference)
            await mixer.addOutput(session.stream)
            let telemetry = PublishTelemetry()
            self.telemetry = telemetry
            await session.stream.setBitRateStrategy(telemetry)
            telemetryTask = Task { [weak self] in
                while !Task.isCancelled {
                    guard let self else { return }
                    self.networkReport = self.readyState == .open ? await telemetry.report : nil
                    if self.readyState == .open, let stream = await session.stream as? RTMPStream {
                        self.measuredFPS = await stream.currentFPS
                    } else { self.measuredFPS = nil }
                    try? await Task.sleep(for: .seconds(1))
                }
            }
        } catch {
            await closePrimarySession()
            self.error = error
            isShowError = true
            return false
        }
        return true
    }

    private func configureOutput(_ stream: any StreamConvertible, preference: PreferenceViewModel) async throws -> String {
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
        let audioBitRate = audioBitRate
        let videoBitRate = videoBitRate
        let outputResolution = outputResolution
        let outputCodec = outputCodec
        let frameRate = isTestSignal ? 30 : mixerFPS.frameRate
        let useHardwareEncoder = useHardwareEncoder
        var audio = await preference.makeAudioCodecSettings(stream.audioSettings)
        if isWHIP { audio.format = .opus }
        else if isSRT { audio.format = .aac }
        audio.bitRate = audioBitRate
        if isTestSignal {
            audio.downmix = false
            audio.channelMap = [0, 1]
        }
        try await stream.setAudioSettings(audio)

        var video = await preference.makeVideoCodecSettings(stream.videoSettings)
        video.bitRate = videoBitRate
        video.videoSize = outputResolution.size
        video.profileLevel = outputCodec.profileLevel
        if (isTestSignal || isWHIP) && outputCodec == .h264 {
            video.profileLevel = AVVideoProfileLevelH264BaselineAutoLevel
            video.allowFrameReordering = false
        }
        video.expectedFrameRate = frameRate
        video.isHardwareAcceleratedEnabled = useHardwareEncoder
        outputCodec.softwareCodec.apply(to: &video)
        try await stream.setVideoSettings(video)
        return "\(outputResolution.rawValue) · \(outputCodec.rawValue) · \(String(describing: audio.format).uppercased()) \(audio.bitRate / 1000) kbps"
    }

    static func usesStreamKey(_ server: String) -> Bool {
        ["rtmp", "rtmps"].contains(URLComponents(string: server.trimmingCharacters(in: .whitespacesAndNewlines))?.scheme?.lowercased() ?? "")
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
            var options: [String: String] = [:]
            let parts = url.absoluteString.split(separator: "?")
            if parts.count > 1 {
                for item in parts[1].split(separator: "&") {
                    let pair = item.split(separator: "=", maxSplits: 1)
                    if pair.count == 2 { options[String(pair[0])] = String(pair[1]) }
                }
            }
            if let mode = options["mode"] { return ["caller", "client"].contains(mode) }
            return options["adapter"] == nil
        case "http", "https": return url.user == nil && url.password == nil
        default: return false
        }
    }

    static func samePublishingEndpoint(_ first: URL?, _ second: URL?) -> Bool {
        guard let first, let second else { return false }
        let protocols = ["rtmp", "rtmps"]
        guard protocols.contains(first.scheme?.lowercased() ?? ""), protocols.contains(second.scheme?.lowercased() ?? "") else {
            return first == second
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

    func startAdditionalPublishing(_ preference: PreferenceViewModel) {
        guard !isShuttingDown, sourceIsRunning, !captureIsStarting, !inputsAreUpdating, !isChangingDynamicRange,
              additionalState == .closed, encodingConfigurationIssue == nil else { return }
        let key = additionalStreamKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = Self.additionalPublishingURL(server: additionalServer, key: key) else {
            additionalIssue = PublishingDestinationError.invalidEndpoint.localizedDescription
            return
        }
        if Self.samePublishingEndpoint(url, primaryEndpoint), isBusy || readyState != .closed {
            additionalIssue = String(localized: "The primary destination already uses this endpoint.")
            return
        }

        let attempt = UUID()
        additionalAttempt = attempt
        additionalEndpoint = url
        additionalIssue = nil
        additionalState = .connecting
        additionalTask = Task { [self] in
            do {
                guard let session = try await StreamSessionBuilderFactory.shared.make(url).setMode(.publish).build() else {
                    throw StreamSessionBuilderFactory.Error.notFound
                }
                additionalSession = session
                await session.setMaxRetryCount(0)
                let output = await session.stream
                _ = try await configureOutput(output, preference: preference)
                try Task.checkCancellation()
                await mixer.addOutput(output)
                try Task.checkCancellation()
                try await session.connect { [weak self] in
                    Task { @MainActor in self?.additionalDisconnected(attempt) }
                }
                try await Self.waitUntilConnected(session)
                guard additionalAttempt == attempt else { throw CancellationError() }
                if additionalState == .connecting { additionalState = .open }
                additionalMonitor = Task { [weak self] in
                    while !Task.isCancelled {
                        try? await Task.sleep(for: .milliseconds(500))
                        guard !Task.isCancelled else { return }
                        if await !session.connected {
                            self?.additionalDisconnected(attempt)
                            return
                        }
                    }
                }
            } catch {
                if !Task.isCancelled {
                    additionalIssue = (error as? PublishingDestinationError)?.localizedDescription ?? String(localized: "Couldn't publish to the second destination. Check its URL, key, and encoder settings.")
                }
                await closeAdditionalSession()
            }
        }
    }

    func stopAdditionalPublishing() {
        guard additionalState == .open else { return }
        additionalState = .closing
        additionalTask = Task { await closeAdditionalSession() }
    }

    private func additionalDisconnected(_ attempt: UUID) {
        guard additionalAttempt == attempt, additionalState == .open || additionalState == .connecting else { return }
        additionalIssue = String(localized: "The second destination disconnected.")
        additionalState = .closing
        let connection = additionalTask
        additionalTask = Task {
            await connection?.value
            await closeAdditionalSession()
        }
    }

    private func closeAdditionalSession() async {
        additionalAttempt = UUID()
        additionalMonitor?.cancel()
        if let additionalSession {
            self.additionalSession = nil
            await mixer.removeOutput(additionalSession.stream)
            try? await additionalSession.close()
        }
        additionalEndpoint = nil
        additionalState = .closed
    }

    func startRunning(_ preference: PreferenceViewModel) {
        isShuttingDown = false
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
        primaryAttempt = UUID()
        primaryMonitor?.cancel()
        additionalMonitor?.cancel()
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
        publishingTask?.cancel()
        additionalTask?.cancel()
        let additional = additionalTask
        let startup = startupTask
        let publishing = publishingTask
        shutdownTask = Task {
            await previousShutdown?.value
            await startup?.value
            await publishing?.value
            await additional?.value
            await closeAdditionalSession()
            await inputs?.value
            await monitoring?.value
            await recording.finish()
            await mixer.setMonitoringEnabled(false)
            telemetryTask?.cancel()
            telemetryTask = nil
            networkReport = nil
            measuredFPS = nil
            signal.stop()
            sourceIsRunning = false
            await waitForRecordingOperation()
            if isRecordingSignal { try? await recordSignal(start: false) }
            await mixer.removeOutput(mcpFrames)
            mcpFrames.clear()
            await mixer.removeOutput(preview)
            if stoppingSource == .camera { await sceneEditor.stop() }
            await screenCapture.stop()
            await closePrimarySession()
            await MacCaptureCoordinator.shared.deactivate(mixer)
            await mixer.stopRunning()
        }
    }

    func setVisualEffet(_ videoEffect: VideoEffectItem) {
        sceneEditor.setEffect(videoEffect)
    }

    func setMixerFrameRate(_ fps: Float64) {
        Task {
            do {
                try await mixer.setFrameRate(fps)
                for session in [session, additionalSession].compactMap({ $0 }) {
                    let stream = await session.stream
                    var video = await stream.videoSettings
                    video.expectedFrameRate = fps
                    try await stream.setVideoSettings(video)
                }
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
