import AVFoundation
import HaishinKit
import MCPHaishinKit
import RTCHaishinKit
import RTMPHaishinKit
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

    func prepareMcpTestSource() { if readyState == .closed && !isBusy { source = .testSignal } }

    func setSource(_ source: Source, preference: PreferenceViewModel) async throws {
        guard !recording.isActive, !sourceBusy, !recordingBusy, !isBusy, readyState == .closed, !isRecordingSignal else { throw CocoaError(.validationMissingMandatoryProperty) }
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
    private var tasks: [Task<Void, Swift.Error>] = []
    private var telemetryTask: Task<Void, Never>?
    private var telemetry: PublishTelemetry?
    private var startupTask: Task<Void, Never>?
    private var publishingTask: Task<Void, Never>?
    private var shutdownTask: Task<Void, Never>?
    private var session: (any StreamSession)?
    private var currentPosition: AVCaptureDevice.Position = .back
    let preview = PreviewController()

    var encodingConfigurationIssue: String? {
        guard mixerDynamicRangeMode != outputCodec.dynamicRangeMode else { return nil }
        return mixerDynamicRangeMode == .hdr
            ? String(localized: "Select HEVC Main10 (HDR), or turn off Mixer HDR before publishing.")
            : String(localized: "Turn on Mixer HDR to publish with HEVC Main10 (HDR).")
    }

    func setMixerDynamicRangeMode(_ mode: DynamicRangeMode) {
        guard !recording.isActive, !isBusy, readyState == .closed, !captureIsStarting, !isChangingDynamicRange else { return }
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
        guard !isBusy, !isChangingDynamicRange, readyState == .closed, encodingConfigurationIssue == nil else { return }
        isBusy = true
        publishingTask = Task {
            defer { isBusy = false }
            if let session { await mixer.removeOutput(session.stream) }
            tasks.forEach { $0.cancel() }
            tasks.removeAll()
            telemetryTask?.cancel()
            networkReport = nil
            measuredFPS = nil
            activeEncodingDescription = nil
            session = nil
            guard await makeSession(preference, endpoint: endpoint, configuration: configuration), let session, !Task.isCancelled else { return }
            do {
                try await session.connect {
                    Task { @MainActor in
                        self.isShowError = true
                    }
                }
                if Task.isCancelled { try? await session.close() }
            } catch {
                guard !Task.isCancelled else { return }
                self.error = error
                self.isShowError = true
                logger.error(error)
            }
        }
    }

    func stopPublishing() {
        guard !isBusy else { return }
        isBusy = true
        Task {
            defer { isBusy = false }
            do {
                try await session?.close()
            } catch {
                logger.error(error)
            }
        }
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

            tasks.append(Task {
                for await readyState in await session.readyState {
                    self.readyState = readyState
                }
            })
        } catch {
            self.error = error
            isShowError = true
            return false
        }
        do {
            if let session {
                var audio = await preference.makeAudioCodecSettings(session.stream.audioSettings)
                audio.bitRate = audioBitRate
                if source == .testSignal {
                    audio.downmix = false
                    audio.channelMap = [0, 1]
                }
                try await session.stream.setAudioSettings(audio)
            }
        } catch {
            self.error = error
            isShowError = true
            return false
        }
        do {
            if let session {
                var video = await preference.makeVideoCodecSettings(session.stream.videoSettings)
                video.bitRate = videoBitRate
                video.videoSize = outputResolution.size
                video.profileLevel = outputCodec.profileLevel
                if source == .testSignal && outputCodec == .h264 {
                    video.profileLevel = AVVideoProfileLevelH264BaselineAutoLevel
                    video.allowFrameReordering = false
                }
                video.expectedFrameRate = source == .testSignal ? 30 : mixerFPS.frameRate
                video.isHardwareAcceleratedEnabled = useHardwareEncoder
                outputCodec.softwareCodec.apply(to: &video)
                try await session.stream.setVideoSettings(video)
                let audio = await session.stream.audioSettings
                activeEncodingDescription = "\(outputResolution.rawValue) · \(outputCodec.rawValue) · \(String(describing: audio.format).uppercased()) \(audio.bitRate / 1000) kbps"
            }
        } catch {
            self.error = error
            isShowError = true
            return false
        }
        return true
    }

    func startRunning(_ preference: PreferenceViewModel) {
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
        let startup = startupTask
        let publishing = publishingTask
        shutdownTask = Task {
            await previousShutdown?.value
            await startup?.value
            await publishing?.value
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
            try? await session?.close()
            await MacCaptureCoordinator.shared.deactivate(mixer)
            await mixer.stopRunning()
            if let session {
                await mixer.removeOutput(session.stream)
            }
            tasks.forEach { $0.cancel() }
            tasks.removeAll()
        }
    }

    func setVisualEffet(_ videoEffect: VideoEffectItem) {
        sceneEditor.setEffect(videoEffect)
    }

    func setMixerFrameRate(_ fps: Float64) {
        Task {
            do {
                try await mixer.setFrameRate(fps)
                if let session {
                    var video = await session.stream.videoSettings
                    video.expectedFrameRate = fps
                    try await session.stream.setVideoSettings(video)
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
