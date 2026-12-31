@preconcurrency import AVFoundation

#if canImport(UIKit)
import UIKit
#endif

/// Mixes captured and manually supplied audio and video for streaming.
public final actor MediaMixer {
    static let defaultFrameRate: Float64 = 30
    // Give control operations a chance to run after each group of audio or video frames.
    private static let deliveryBatchSize = 16

    /// The error domain codes.
    public enum Error: Swift.Error {
        /// The mixer failed to failed to attach device.
        case failedToAttach(_ error: any Swift.Error)
        /// The mixer missing a device of track.
        case deviceNotFound
    }

    /// An enumeration defines the capture session mode used for video/audio input.
    public enum CaptureSessionMode: String, Codable, Sendable {
        /// Uses a standard `AVCaptureSession`
        case single
        /// Uses an `AVCaptureMultiCamSession`
        case multi
        /// Does not use a `AVCaptureSession`. Set this when using ReplayKit, as AVCaptureSession is not required.
        case manual

        func makeSession() -> (any CaptureSessionConvertible) {
            switch self {
            case .single:
                let session = CaptureSession()
                session.isMultiCamSessionEnabled = false
                return session
            case .multi:
                let session = CaptureSession()
                session.isMultiCamSessionEnabled = true
                return session
            case .manual:
                return NullCaptureSession()
            }
        }
    }

    /// The offscreen rendering object.
    @ScreenActor
    public private(set) lazy var screen = Screen()

    /// The capture session mode.
    public let captureSessionMode: CaptureSessionMode

    /// Indicates whether the mixer combines multiple audio tracks, such as ReplayKit app and microphone audio.
    ///
    /// The main track drives rendering. When a secondary track has a gap, the mixer pads
    /// at most one second or 16,384 input frames, whichever is longer, per submission.
    /// This bounds the silence queued ahead of the submitted PCM while the main track waits.
    public let isMultiTrackAudioMixingEnabled: Bool

    /// The dynamic range mode.
    public private(set) var dynamicRangeMode: DynamicRangeMode = .sdr

    #if os(iOS) || os(tvOS)
    /// The AVCaptureMultiCamSession enabled.
    @available(tvOS 17.0, *)
    public var isMultiCamSessionEnabled: Bool {
        session.isMultiCamSessionEnabled
    }
    #endif

    #if os(iOS) || os(macOS) || os(tvOS)
    /// The device torch indicating wheter the turn on(TRUE) or not(FALSE).
    public var isTorchEnabled: Bool {
        videoIO.isTorchEnabled
    }

    /// The sessionPreset for the AVCaptureSession.
    @available(tvOS 17.0, *)
    public var sessionPreset: AVCaptureSession.Preset {
        session.sessionPreset
    }
    #endif

    /// The audio monitoring enabled or not.
    public var isMonitoringEnabled: Bool {
        audioInput.isMonitoringEnabled
    }

    /// The audio mixer settings.
    public var audioMixerSettings: AudioMixerSettings {
        audioInput.settings
    }

    /// The video mixer settings.
    public var videoMixerSettings: VideoMixerSettings {
        videoInput.settings
    }

    /// The audio input formats.
    public var audioInputFormats: [UInt8: AVAudioFormat] {
        audioInput.inputFormats
    }

    /// The video input formats.
    public var videoInputFormats: [UInt8: CMFormatDescription] {
        videoInput.inputFormats
    }

    /// The output frame rate.
    public private(set) var frameRate = MediaMixer.defaultFrameRate

    /// The AVCaptureSession is in a running state or not.
    @available(tvOS 17.0, *)
    public var isCapturing: Bool {
        session.isCapturing
    }

    /// The interrupts events is occured or not.
    public var isInterputted: AsyncStream<Bool> {
        session.isInturreped
    }

    #if os(iOS) || os(macOS)
    /// The video orientation for stream.
    public var videoOrientation: AVCaptureVideoOrientation {
        videoIO.videoOrientation
    }
    #endif

    /// Whether the mixer is accepting captured and manually supplied samples.
    public private(set) var isRunning = false

    private var outputs: [any MediaMixerOutput] = []
    private var subscriptions: [Task<Void, Never>] = []
    private var isInBackground = false
    private var renderingTask: Task<Void, Never>?
    private var videoModeGeneration: UInt64 = 0
    private var screenReset: Task<Void, Never>?
    private var screenTrackUpdate: Task<Void, Never>?
    private var runtimeErrors: Task<Void, Never>?
    private nonisolated let audioInput: AudioMixerInput
    private nonisolated let videoInput = VideoMixer()
    private lazy var audioIO = AudioCaptureUnit(session, input: audioInput)
    private lazy var videoIO = VideoCaptureUnit(session, input: videoInput)
    private lazy var session: (any CaptureSessionConvertible) = captureSessionMode.makeSession()
    @ScreenActor
    private lazy var displayLink = DisplayLinkChoreographer()

    /// Creates a new instance.
    ///
    /// - Parameters:
    ///   - captureSessionMode: Specifies the capture session mode.
    ///   - multiTrackAudioMixingEnabled: Specifies the feature to mix multiple audio tracks. For example, it is possible to mix .appAudio and .micAudio from ReplayKit.
    public init(
        captureSessionMode: CaptureSessionMode = .single,
        multiTrackAudioMixingEnabled: Bool = false
    ) {
        audioInput = AudioMixerInput(multiTrack: multiTrackAudioMixingEnabled)
        self.captureSessionMode = captureSessionMode
        self.isMultiTrackAudioMixingEnabled = multiTrackAudioMixingEnabled
    }

    /// Attaches a video device.
    ///
    /// If you want to use the multi-camera feature, please make create a MediaMixer with a multiCamSession mode for iOS.
    /// ```swift
    /// let mixer = MediaMixer(captureSessionMode: .multi)
    /// ```
    @available(tvOS 17.0, *)
    public func attachVideo(_ device: AVCaptureDevice?, track: UInt8 = 0, configuration: VideoDeviceConfigurationBlock? = nil) async throws {
        return try await withCheckedThrowingContinuation { continuation in
            do {
                try videoIO.attachVideo(track, device: device, configuration: configuration)
                continuation.resume()
            } catch {
                continuation.resume(throwing: Error.failedToAttach(error))
            }
        }
    }

    /// Configurations for a video device.
    @available(tvOS 17.0, *)
    public func configuration(video track: UInt8, configuration: VideoDeviceConfigurationBlock) throws {
        guard let unit = videoIO.devices[track] else {
            throw Error.deviceNotFound
        }
        try configuration(unit)
    }

    #if os(iOS) || os(macOS) || os(tvOS)
    /// Attaches an audio device.
    ///
    /// - Attention: You can perform multi-microphone capture by specifying as follows on macOS. Unfortunately, it seems that only one microphone is available on iOS.
    ///
    /// ```swift
    /// let mixer = MediaMixer(multiTrackAudioMixingEnabled: true)
    ///
    /// var audios = AVCaptureDevice.devices(for: .audio)
    /// if let device = audios.removeFirst() {
    ///    mixer.attachAudio(device, track: 0)
    /// }
    /// if let device = audios.removeFirst() {
    ///    mixer.attachAudio(device, track: 1)
    /// }
    /// ```
    @available(tvOS 17.0, *)
    public func attachAudio(_ device: AVCaptureDevice?, track: UInt8 = 0, configuration: AudioDeviceConfigurationBlock? = nil) async throws {
        return try await withCheckedThrowingContinuation { continuation in
            do {
                try audioIO.attachAudio(track, device: device, configuration: configuration)
                continuation.resume()
            } catch {
                continuation.resume(throwing: Error.failedToAttach(error))
            }
        }
    }

    /// Configurations for an audio device.
    @available(tvOS 17.0, *)
    public func configuration(audio track: UInt8, configuration: AudioDeviceConfigurationBlock) throws {
        guard let unit = audioIO.devices[track] else {
            throw Error.deviceNotFound
        }
        try configuration(unit)
    }

    /// Sets the device torch indicating wheter the turn on(TRUE) or not(FALSE).
    public func setTorchEnabled(_ torchEnabled: Bool) {
        videoIO.isTorchEnabled = torchEnabled
    }

    /// Sets the sessionPreset for the AVCaptureSession.
    @available(tvOS 17.0, *)
    public func setSessionPreset(_ sessionPreset: AVCaptureSession.Preset) {
        session.sessionPreset = sessionPreset
    }
    #endif

    #if os(iOS) || os(macOS)
    /// Sets the video orientation for stream.
    public func setVideoOrientation(_ videoOrientation: AVCaptureVideoOrientation) {
        videoIO.videoOrientation = videoOrientation
        // https://github.com/shogo4405/HaishinKit.swift/issues/190
        if videoIO.isTorchEnabled {
            videoIO.isTorchEnabled = true
        }
    }
    #endif

    /// Supplies an image or PCM sample to the running mixer.
    ///
    /// Call directly from a synchronous producer after ``startRunning()`` returns.
    /// Each call synchronously joins the capture queue for its media type and
    /// can block behind earlier input. Submit each track in order. Delivery to
    /// outputs is asynchronous and input submitted while stopped is ignored.
    ///
    /// Audio is consumed before returning. The mixer and its outputs can retain
    /// video without copying pixels. Do not modify or invalidate a submitted
    /// video sample or reuse its image storage while it is in use.
    /// When switching between PCM sample buffers and `AVAudioTime`, the mixer compares
    /// the presentation timestamp with the host time if available. Differences of more
    /// than 16,384 input frames from the expected time start a new clock reference.
    /// - Parameters:
    ///   - sampleBuffer: The sample and its original timing.
    ///   - track: The input track number. The default is zero.
    nonisolated public func append(_ sampleBuffer: CMSampleBuffer, track: UInt8 = 0) {
        switch sampleBuffer.formatDescription?.mediaType {
        case .audio:
            audioInput.append(track, buffer: sampleBuffer)
        case .video:
            videoInput.append(track, buffer: sampleBuffer)
        default:
            break
        }
    }

    /// Changes the video mixer configuration. Changing rendering modes discards
    /// pending mixed frames from the previous mode. Source tracks stay live.
    /// - Parameter settings: The configuration to apply to subsequent input.
    public func setVideoMixerSettings(_ settings: VideoMixerSettings) {
        let generation = videoInput.setSettings(settings)
        if generation != videoModeGeneration {
            videoModeGeneration = generation
            setVideoRenderingMode(settings.mode)
        }
        screenTrackUpdate?.cancel()
        screenTrackUpdate = Task { @ScreenActor in
            guard !Task.isCancelled else { return }
            screen.videoTrackScreenObject.track = settings.mainTrack
        }
    }

    /// Sets the output frame rate of the mixer.
    ///
    /// This is distinct from the camera capture rate, which can be configured separately as shown below.
    /// ```swift
    /// try? await mixer.configuration(video: 0) { video in
    ///     try? video.setFrameRate(fps)
    /// }
    /// ```
    public func setFrameRate(_ frameRate: Float64) throws {
        switch videoMixerSettings.mode {
        case .passthrough:
            if #available(tvOS 17.0, *) {
                try videoIO.devices.first?.value.setFrameRate(frameRate)
            }
        case .offscreen:
            Task { @ScreenActor in
                displayLink.preferredFramesPerSecond = Int(frameRate)
            }
        }
        self.frameRate = frameRate
    }

    /// Sets the dynamic range mode.
    ///
    /// Warnings: It takes some time for changes to be applied to the camera device, so it’s better not to modify it dynamically during a live stream.
    public func setDynamicRangeMode(_ dynamicRangeMode: DynamicRangeMode) throws {
        guard self.dynamicRangeMode != dynamicRangeMode else {
            return
        }
        Task { @ScreenActor in
            screen.dynamicRangeMode = dynamicRangeMode
        }
        videoIO.dynamicRangeMode = dynamicRangeMode
        self.dynamicRangeMode = dynamicRangeMode
    }

    /// Sets the audio mixer settings.
    public func setAudioMixerSettings(_ settings: AudioMixerSettings) {
        audioInput.settings = settings
    }

    /// Sets the audio monitoring enabled or not.
    public func setMonitoringEnabled(_ monitoringEnabled: Bool) {
        audioInput.isMonitoringEnabled = monitoringEnabled
    }

    /// Starts capturing from input devices.
    ///
    /// Internally, it is called either when the view is attached or just before publishing. In other cases, please call this method if you want to manually start the capture.
    @available(tvOS 17.0, *)
    public func startCapturing() {
        guard !session.isRunning else {
            session.startRunningIfNeeded()
            return
        }
        session.startRunning()
        let synchronizationClock = session.synchronizationClock
        Task { @ScreenActor in
            screen.synchronizationClock = synchronizationClock
        }
        let errors = session.runtimeError
        runtimeErrors?.cancel()
        runtimeErrors = Task { [weak self] in
            for await runtimeError in errors {
                guard !Task.isCancelled else { return }
                await self?.sessionRuntimeErrorOccured(runtimeError)
            }
        }
    }

    /// Stops capturing from input devices.
    @available(tvOS 17.0, *)
    public func stopCapturing() {
        runtimeErrors?.cancel()
        runtimeErrors = nil
        guard session.isRunning else {
            return
        }
        session.stopRunning()
        Task { @ScreenActor in
            screen.synchronizationClock = nil
        }
    }

    /// Submits PCM audio to the running mixer and consumes the frames before returning.
    ///
    /// Call directly from a synchronous producer after ``startRunning()`` returns.
    /// Submit each track in order. The call can block on the audio capture queue
    /// during mixing and conversion. Delivery to outputs is asynchronous and
    /// input submitted while stopped is ignored.
    ///
    /// - Parameters:
    ///   - audioBuffer: PCM frames that remain valid for this call. Compressed audio is ignored.
    ///   - when: The time of the first frame. Use one clock per track. If consecutive inputs
    ///     share only a host clock, including a switch to or from a Core Media timestamp,
    ///     a jump of more than 16,384 input frames from the expected time starts a new
    ///     clock reference. The output timeline continues without padding the jump.
    ///     If a device's sample counter jumps beyond that window while host time stays
    ///     within it, the mixer measures the gap on the host clock and adopts the new counter.
    ///   - track: The audio track number. The default is zero.
    nonisolated public func append(_ audioBuffer: AVAudioBuffer, when: AVAudioTime, track: UInt8 = 0) {
        guard let pcm = audioBuffer as? AVAudioPCMBuffer else { return }
        audioInput.append(track, buffer: pcm, when: when)
    }

    /// Configurations for the AVCaptureSession.
    /// - Attention: Internally, there is no need for developers to call beginConfiguration() and func commitConfiguration() as they are called automatically.
    @available(tvOS 17.0, *)
    public func configuration(_ lambda: @Sendable (_ session: AVCaptureSession) throws -> Void) rethrows {
        try session.configuration(lambda)
    }

    /// Adds an output observer.
    public func addOutput(_ output: some MediaMixerOutput) {
        guard !outputs.contains(where: { $0 === output }) else {
            return
        }
        outputs.append(output)
    }

    /// Removes an output observer.
    public func removeOutput(_ output: some MediaMixerOutput) {
        if let index = outputs.firstIndex(where: { $0 === output }) {
            outputs.remove(at: index)
        }
    }

    private func setVideoRenderingMode(_ mode: VideoMixerSettings.Mode) {
        guard isRunning else { return }
        renderingTask?.cancel()
        let preferredRate = Int(frameRate)
        let generation = videoModeGeneration
        renderingTask = Task { @ScreenActor [weak self] in
            guard !Task.isCancelled, let displayLink = self?.displayLink else { return }
            displayLink.stopRunning()
            guard mode == .offscreen, self?.screen.prepareVideo(generation: generation) == true else { return }
            displayLink.preferredFramesPerSecond = preferredRate
            let frames = displayLink.updateFrames
            displayLink.startRunning()
            for await update in frames {
                guard !Task.isCancelled, let self else { return }
                guard let buffer = screen.makeSampleBuffer(update) else { continue }
                await deliverRenderedVideo(buffer)
            }
        }
    }

    private func deliverRenderedVideo(_ sample: CMSampleBuffer) {
        for output in outputs where output.videoTrackId == .max {
            guard !Task.isCancelled else { return }
            output.mixer(self, didOutput: sample)
        }
    }

    @ScreenActor
    private func appendToScreen(_ frame: VideoMixer.Frame) {
        guard !Task.isCancelled, screen.prepareVideo(generation: frame.modeGeneration) else { return }
        screen.append(frame.track, buffer: frame.input)
        if frame.isMainTrack {
            screen.setVideoCaptureLatency(frame.input.presentationTimeStamp)
        }
    }

    private func deliver(_ frame: VideoMixer.Frame) async {
        guard !Task.isCancelled else { return }
        if frame.isOffscreen {
            await screenTrackUpdate?.value
            if frame.modeGeneration == videoModeGeneration {
                await appendToScreen(frame)
            }
        }
        for output in outputs {
            guard !Task.isCancelled else { return }
            let track = output.videoTrackId
            if track == UInt8.max {
                if frame.modeGeneration == videoModeGeneration, let mixed = frame.output {
                    output.mixer(self, didOutput: mixed)
                }
            } else if track == frame.track {
                output.mixer(self, didOutput: frame.input)
            }
        }
    }

    private func deliver(_ frame: AudioMixerInput.Frame) {
        for output in outputs where output.audioTrackId == .max {
            guard !Task.isCancelled else { return }
            output.mixer(self, didOutput: frame.buffer, when: frame.when)
        }
    }

    #if os(iOS) || os(tvOS) || os(visionOS)
    private func setInBackground(_ isInBackground: Bool) {
        self.isInBackground = isInBackground
        guard #available(tvOS 17.0, *), !session.isMultitaskingCameraAccessEnabled else {
            return
        }
        if isInBackground {
            videoIO.suspend()
        } else {
            videoIO.resume()
            session.startRunningIfNeeded()
        }
    }

    @available(tvOS 17.0, *)
    private func didAudioSessionInterruption(_ notification: Notification) {
        guard
            let userInfo = notification.userInfo,
            let typeValue = userInfo[AVAudioSessionInterruptionTypeKey] as? UInt,
            let type = AVAudioSession.InterruptionType(rawValue: typeValue) else {
            return
        }
        switch type {
        case .began:
            // video capture continues even while an incoming call is ringing.
            audioIO.suspend()
            session.startRunningIfNeeded()
            logger.info("Audio suspended due to system interruption.")
        case .ended:
            let optionsValue = userInfo[AVAudioSessionInterruptionOptionKey] as? UInt
            let options = AVAudioSession.InterruptionOptions(rawValue: optionsValue ?? 0)
            if options.contains(.shouldResume) {
                audioIO.resume()
            }
            logger.info("Audio resumed after system interruption")
        default: ()
        }
    }
    #endif

    @available(tvOS 17.0, *)
    private func sessionRuntimeErrorOccured(_ error: AVError) async {
        switch error.code {
        #if os(iOS) || os(tvOS) || os(visionOS)
        case .mediaServicesWereReset:
            session.startRunningIfNeeded()
        #endif
        #if os(iOS) || os(tvOS) || os(macOS)
        case .unsupportedDeviceActiveFormat:
            guard let device = error.device, let format = device.videoFormat(
                width: session.sessionPreset.width ?? Int32.max,
                height: session.sessionPreset.height ?? Int32.max,
                frameRate: frameRate,
                isMultiCamSupported: session.isMultiCamSessionEnabled
            ), device.activeFormat != format else {
                return
            }
            do {
                try device.lockForConfiguration()
                device.activeFormat = format
                if format.isFrameRateSupported(frameRate) {
                    device.activeVideoMinFrameDuration = CMTime(value: 100, timescale: CMTimeScale(100 * frameRate))
                    device.activeVideoMaxFrameDuration = CMTime(value: 100, timescale: CMTimeScale(100 * frameRate))
                }
                device.unlockForConfiguration()
                session.startRunningIfNeeded()
            } catch {
                logger.warn(error)
            }
        #endif
        case .unknown:
            // AVFoundationErrorDomain Code=-11800 "The operation could not be completed"
            if error.errorCode == -11800 && !isInBackground {
                session.startRunningIfNeeded()
            }
        default:
            break
        }
    }
}

extension MediaMixer: AsyncRunner {
    // MARK: AsyncRunner
    /// Starts mixing and installs the audio and video consumers before returning.
    /// Calling this method again while running has no effect.
    public func startRunning() async {
        while let reset = screenReset {
            await reset.value
            if screenReset == reset { screenReset = nil }
        }
        guard !isRunning else { return }
        isRunning = true
        videoInput.start { queue in
            queue.startBatched(on: self, maxBatchSize: Self.deliveryBatchSize) { mixer, frame in
                await mixer.deliver(frame)
            }
        }
        audioInput.start { queue in
            queue.startBatched(on: self, maxBatchSize: Self.deliveryBatchSize) { mixer, frame in
                mixer.deliver(frame)
            }
        }
        setVideoRenderingMode(videoMixerSettings.mode)
        if #available(tvOS 17.0, *) {
            startCapturing()
        }
        #if os(iOS) || os(tvOS) || os(visionOS)
        subscriptions.append(Task {
            for await _ in NotificationCenter.default.notifications(
                named: UIApplication.didEnterBackgroundNotification
            ) {
                setInBackground(true)
            }
        })
        subscriptions.append(Task {
            for await _ in NotificationCenter.default.notifications(
                named: UIApplication.willEnterForegroundNotification
            ) {
                setInBackground(false)
            }
        })
        if #available(tvOS 17.0, *) {
            subscriptions.append(Task {
                for await notification in NotificationCenter.default.notifications(
                    named: AVAudioSession.interruptionNotification,
                    object: AVAudioSession.sharedInstance()
                ) {
                    didAudioSessionInterruption(notification)
                }
            })
        }
        #endif
    }

    /// Ends capture, cancels pending deliveries, and resets offscreen rendering.
    /// Input submitted while stopped is ignored. A subsequent start uses fresh audio timing.
    public func stopRunning() async {
        guard isRunning else {
            await screenReset?.value
            return
        }
        isRunning = false
        renderingTask?.cancel()
        renderingTask = nil
        subscriptions.forEach { $0.cancel() }
        subscriptions.removeAll()
        audioInput.finish()
        videoInput.finish()
        if #available(tvOS 17.0, *) {
            stopCapturing()
        }
        let reset = Task { @ScreenActor in
            displayLink.stopRunning()
            screen.reset()
        }
        screenReset = reset
        await reset.value
        if screenReset == reset { screenReset = nil }
    }
}
