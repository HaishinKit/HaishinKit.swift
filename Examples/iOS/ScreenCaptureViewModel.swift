#if canImport(ScreenCaptureKit) && !targetEnvironment(simulator)
import AVFoundation
import HaishinKit
import ImageIO
@preconcurrency import ScreenCaptureKit
import SwiftUI

/// A manual mixer receives ScreenCaptureKit buffers without opening an AVCaptureSession.
@available(iOS 27.0, *)
@MainActor
final class ScreenCaptureViewModel: NSObject, ObservableObject {
    @Published private(set) var isSharing = false
    @Published private(set) var isBusy = false
    @Published private(set) var isPicking = false
    @Published private(set) var microphoneEnabled = false
    @Published private(set) var readyState: StreamSessionReadyState = .closed
    @Published private(set) var errorMessage: String?
    var isAvailable: Bool { SCContentSharingPicker.shared.isAvailable }

    private var mixer = MediaMixer(captureSessionMode: .manual, multiTrackAudioMixingEnabled: true)
    private var stream: SCStream?
    private var output: IOSScreenCaptureOutput?
    private var consumers: [Task<Void, Never>] = []
    private var publishing: ScreenCapturePublishingAttempt?
    private var operation: Task<Void, Never>?
    private var generation = 0
    private var observing = false
    private var preference: PreferenceViewModel?

    func chooseContent(inApp: Bool, preference: PreferenceViewModel) {
        guard !isBusy, !isPicking, !isSharing else { return }
        errorMessage = nil
        guard isAvailable else {
            errorMessage = String(localized: "Screen capture requires Xcode 27 and a supported iOS 27 device.", table: "ScreenCapture")
            return
        }
        self.preference = preference
        let picker = SCContentSharingPicker.shared
        if !observing { picker.add(self); observing = true }
        var options = SCContentSharingPickerConfiguration()
        options.showsMicrophoneControl = true
        picker.defaultConfiguration = options
        picker.isActive = true
        isPicking = true
        if inApp { picker.presentForCurrentApplication() }
        else { picker.present() }
    }

    func startPublishing() {
        guard isSharing, !isBusy, publishing == nil, let preference else { return }
        let attempt = ScreenCapturePublishingAttempt()
        publishing = attempt
        readyState = .connecting
        errorMessage = nil
        let mixer = mixer
        attempt.onDisconnect = { [weak self, weak attempt] in
            guard let attempt else { return }
            self?.publishingDidDisconnect(attempt)
        }
        attempt.run({ [weak self] attempt in
            guard let url = preference.makeURL() else { throw URLError(.badURL) }
            try ScreenCaptureEndpoint.validate(url)
            guard let session = try await StreamSessionBuilderFactory.shared.make(url).setMode(.publish).build() else {
                throw URLError(.unsupportedURL)
            }
            attempt.setCleanup(detach: { await mixer.removeOutput(session.stream) }, close: {
                do { try await session.close() }
                catch { logger.warn(error) }
            })
            guard attempt.isActive else { return }
            var video = preference.makeVideoCodecSettings(await session.stream.videoSettings)
            video.videoSize = .init(width: 720, height: 1280)
            video.scalingMode = .letterbox
            try await session.stream.setVideoSettings(video)
            try await session.stream.setAudioSettings(preference.makeAudioCodecSettings(await session.stream.audioSettings))
            await session.stream.setVideoInputBufferCounts(3)
            await mixer.addOutput(session.stream)
            guard attempt.isActive else { return }
            attempt.observer = Task { [weak self, weak attempt] in
                for await state in await session.readyState {
                    guard let self, let attempt, attempt.isActive, self.publishing === attempt else { break }
                    // Each session initially emits .closed before connect has started.
                    if state == .closed && self.readyState == .connecting { continue }
                    if state == .closed {
                        attempt.didDisconnect()
                        break
                    }
                    self.readyState = state
                }
            }
            try await session.connect { [weak attempt] in
                Task { @MainActor in
                    guard let attempt else { return }
                    attempt.didDisconnect()
                }
            }
        }, failed: { [weak self, weak attempt] error in
            guard let self, let attempt, self.publishing === attempt else { return }
            self.errorMessage = error.localizedDescription
            self.stopPublishing()
        })
    }

    func stopPublishing() {
        _ = detachPublishing()
    }

    private func publishingDidDisconnect(_ attempt: ScreenCapturePublishingAttempt) {
        guard attempt.isActive, publishing === attempt else { return }
        errorMessage = String(localized: "The publishing connection closed. You can start publishing again.", table: "ScreenCapture")
        stopPublishing()
    }

    private func detachPublishing() -> Task<Void, Never>? {
        let previous = publishing
        publishing = nil
        readyState = .closed
        return previous?.stop()
    }

    /// Also used when leaving the tab; invalidates pending picker/start callbacks immediately.
    func stopSharing() {
        generation += 1
        let revision = generation
        isBusy = true
        isPicking = false
        preference = nil
        removePicker()
        let previous = operation
        operation = Task { [weak self] in
            await previous?.value
            guard let self else { return }
            await self.tearDown()
            if self.generation == revision { self.isBusy = false }
        }
    }

    private func begin(_ filter: SCContentFilter) {
        guard isPicking, !isBusy, preference != nil else { return }
        isPicking = false
        isBusy = true
        let revision = generation
        operation = Task { [weak self] in
            guard let self else { return }
            defer { if self.generation == revision { self.isBusy = false } }
            do {
                let audioSession = AVAudioSession.sharedInstance()
                if filter.isMicrophoneEnabled {
                    try audioSession.setCategory(.playAndRecord, mode: .videoRecording,
                                                 options: [.mixWithOthers, .defaultToSpeaker, .allowBluetoothHFP])
                } else {
                    try audioSession.setCategory(.playback, mode: .default, options: [.mixWithOthers])
                }
                try audioSession.setActive(true)
                self.mixer = MediaMixer(captureSessionMode: .manual, multiTrackAudioMixingEnabled: true)
                var videoMix = await self.mixer.videoMixerSettings
                videoMix.mode = .passthrough
                await self.mixer.setVideoMixerSettings(videoMix)
                await self.mixer.setAudioMixerSettings(.init(sampleRate: 48_000, channels: 2, mainTrack: filter.isMicrophoneEnabled ? 1 : 0, tracks: [0: .default, 1: .default]))
                await self.mixer.setMonitoringEnabled(false)
                guard self.generation == revision else { return }
                let config = SCStreamConfiguration()
                config.width = 720
                config.height = 1280
                config.capturesAudio = true
                config.sampleRate = 48_000
                config.channelCount = 2
                let output = IOSScreenCaptureOutput()
                let stream = SCStream(filter: filter, configuration: config, delegate: self)
                let queue = DispatchQueue(label: "com.haishinkit.ios-screen-capture")
                try stream.addStreamOutput(output, type: .screen, sampleHandlerQueue: queue)
                try stream.addStreamOutput(output, type: .audio, sampleHandlerQueue: queue)
                if filter.isMicrophoneEnabled {
                    try stream.addStreamOutput(output, type: .microphone, sampleHandlerQueue: queue)
                }
                self.output = output
                self.stream = stream
                let mixer = self.mixer
                let videoFrames = output.video.stream
                self.consumers = [
                    Task.detached {
                        let converter = ScreenCaptureFrameConverter()
                        for await sample in videoFrames {
                            guard !Task.isCancelled else { break }
                            let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]]
                            let raw = attachments?.first?[.videoOrientation] as? UInt32 ?? CGImagePropertyOrientation.up.rawValue
                            guard let orientation = CGImagePropertyOrientation(rawValue: raw),
                                  let frame = converter.convert(sample, orientation: orientation) else { continue }
                            mixer.append(frame)
                        }
                    },
                    Task.detached { [frames = output.audio.stream] in
                        for await frame in frames {
                            guard !Task.isCancelled else { break }
                            mixer.append(frame, track: 0)
                        }
                    },
                    Task.detached { [frames = output.microphone.stream] in
                        for await frame in frames {
                            guard !Task.isCancelled else { break }
                            mixer.append(frame, track: 1)
                        }
                    }
                ]
                await self.mixer.startRunning()
                try await stream.startCapture()
                guard self.generation == revision else { return }
                self.microphoneEnabled = filter.isMicrophoneEnabled
                self.isSharing = true
            } catch {
                guard self.generation == revision else { return }
                self.errorMessage = error.localizedDescription
                await self.tearDown()
            }
        }
    }

    private func removePicker() {
        guard observing else { return }
        SCContentSharingPicker.shared.remove(self)
        SCContentSharingPicker.shared.isActive = false
        observing = false
    }

    private func tearDown() async {
        removePicker()
        let current = stream
        stream = nil
        do { try await current?.stopCapture() }
        catch { if errorMessage == nil { errorMessage = error.localizedDescription } }
        output?.finish()
        consumers.forEach { $0.cancel() }
        for task in consumers { await task.value }
        consumers.removeAll()
        output = nil
        await detachPublishing()?.value
        await mixer.stopRunning()
        isSharing = false
        microphoneEnabled = false
        readyState = .closed
    }
}

@available(iOS 27.0, *)
extension ScreenCaptureViewModel: SCContentSharingPickerObserver, SCStreamDelegate {
    nonisolated func contentSharingPicker(_ picker: SCContentSharingPicker, didCancelFor stream: SCStream?) {
        Task { @MainActor [weak self] in self?.isPicking = false }
    }

    nonisolated func contentSharingPicker(_ picker: SCContentSharingPicker, didUpdateWith filter: SCContentFilter, for stream: SCStream?) {
        guard stream == nil else { return }
        Task { @MainActor [weak self] in
            guard let self, self.observing else { return }
            self.begin(filter)
        }
    }

    nonisolated func contentSharingPickerStartDidFailWithError(_ error: Error) {
        Task { @MainActor [weak self] in
            guard let self, self.observing else { return }
            self.isPicking = false
            self.errorMessage = error.localizedDescription
        }
    }

    nonisolated func stream(_ stream: SCStream, didStopWithError error: Error) {
        let identifier = ObjectIdentifier(stream)
        Task { @MainActor [weak self] in
            guard let self, let current = self.stream, ObjectIdentifier(current) == identifier else { return }
            // The delegate confirms this stream has already stopped. Do not stop it again.
            self.stream = nil
            let reason = error as NSError
            if reason.domain != SCStreamErrorDomain || reason.code != SCStreamError.Code.userStopped.rawValue {
                self.errorMessage = error.localizedDescription
            }
            self.stopSharing()
        }
    }
}

/// Separate bounded queues preserve each audio source's order without a task per callback.
@available(iOS 27.0, *)
private final class IOSScreenCaptureOutput: NSObject, SCStreamOutput {
    let video = AsyncStream<CMSampleBuffer>.makeStream(bufferingPolicy: .bufferingNewest(2))
    let audio = AsyncStream<CMSampleBuffer>.makeStream(bufferingPolicy: .bufferingNewest(16))
    let microphone = AsyncStream<CMSampleBuffer>.makeStream(bufferingPolicy: .bufferingNewest(16))

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard sampleBuffer.isValid, sampleBuffer.dataReadiness == .ready else { return }
        switch type {
        case .screen:
            guard let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
                  let status = attachments.first?[.status] as? Int,
                  status == SCFrameStatus.complete.rawValue else { return }
            video.continuation.yield(sampleBuffer)
        case .audio: audio.continuation.yield(sampleBuffer)
        case .microphone: microphone.continuation.yield(sampleBuffer)
        @unknown default: break
        }
    }

    func finish() {
        video.continuation.finish()
        audio.continuation.finish()
        microphone.continuation.finish()
    }
}

#endif
