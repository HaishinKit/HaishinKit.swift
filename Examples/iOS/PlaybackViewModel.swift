@preconcurrency import AVKit
import Combine
import HaishinKit
@preconcurrency import Logboard
import SwiftUI
import VideoToolbox

@MainActor
final class PlaybackViewModel: ObservableObject {
    @Published private(set) var readyState: StreamSessionReadyState = .closed
    @Published private(set) var error: Error?
    @Published var hasError = false
    @Published var superResolutionEnabled = false {
        didSet { playbackVideoOutput?.isEnabled = superResolutionEnabled }
    }
    @Published private(set) var superResolutionUnavailable = false
    let supportsSuperResolution: Bool = {
        #if os(iOS)
        if #available(iOS 26.0, *) { return VTLowLatencySuperResolutionScalerConfiguration.isSupported }
        #endif
        return false
    }()

    var friendlyErrorMessage: String {
        guard let error else {
            return String(localized: "Something went wrong. Please check your connection and try again.")
        }

        let errorString = String(describing: error).lowercased()

        if errorString.contains("unsupportedcommand") || errorString.contains("error 1") {
            return String(localized: "This server doesn't support watching streams directly. Most streaming servers (like Owncast) require you to watch via a web browser instead.")
        } else if errorString.contains("timeout") || errorString.contains("timedout") {
            return String(localized: "Connection timed out. The server may be offline or the stream URL might be incorrect.")
        } else if errorString.contains("invalidstate") {
            return String(localized: "Unable to connect. Please check that a stream is currently live.")
        } else if errorString.contains("connection") {
            return String(localized: "Couldn't reach the server. Check your internet connection and verify the stream URL in Preferences.")
        } else {
            return String(localized: "Unable to play this stream. The server may not support direct playback, or no stream is currently live.")
        }
    }

    func dismissError() {
        hasError = false
        error = nil
    }

    private var view: (any StreamOutput)?
    private var playbackVideoOutput: PlaybackVideoOutput? { view as? PlaybackVideoOutput }
    private var session: (any StreamSession)?
    private var sessionURL: URL?
    private var stateTask: Task<Void, Never>?
    private var sessionChangeTask: Task<Void, Never>?
    private var sessionGeneration: UInt = 0
    private let audioPlayer = AudioPlayer(audioEngine: AVAudioEngine())
    private var pictureInPictureController: AVPictureInPictureController?
    private let playbackDelegate = PlaybackDelegate()

    func start() async {
        guard let session else {
            return
        }
        let generation = sessionGeneration
        dismissError()
        do {
            if playbackVideoOutput != nil {
                let stream = await session.stream
                guard generation == sessionGeneration else { return }
                playbackVideoOutput?.bind(to: stream)
            }
            let audioSession = AVAudioSession.sharedInstance()
            if audioSession.category != .playAndRecord {
                try audioSession.setCategory(.playback)
            }
            try audioSession.setActive(true)
            try await session.connect {
                Task { @MainActor in
                    guard generation == self.sessionGeneration else { return }
                    self.hasError = true
                }
            }
            if generation != sessionGeneration {
                try? await session.close()
            }
        } catch {
            guard generation == sessionGeneration else {
                try? await session.close()
                return
            }
            self.error = error
            self.hasError = true
        }
    }

    func stop() async {
        playbackVideoOutput?.bind(to: nil)
        do {
            try await session?.close()
        } catch {
            logger.error(error)
        }
    }

    func makeSession(_ url: URL?) async {
        if let url, sessionURL == url { return }
        sessionGeneration &+= 1
        let generation = sessionGeneration
        stateTask?.cancel()
        stateTask = nil
        let previousSession = session
        let previousView = view
        playbackVideoOutput?.bind(to: nil)
        session = nil
        sessionURL = nil
        readyState = .closed
        UIApplication.shared.isIdleTimerDisabled = false
        dismissError()

        // Finish earlier setup/teardown before attaching another node to the shared player.
        let previousChange = sessionChangeTask
        let change = Task { [weak self] in
            await previousChange?.value
            guard let self else { return }
            if let previousSession {
                if let previousView { await previousSession.stream.removeOutput(previousView) }
                await previousSession.stream.attachAudioPlayer(nil)
                try? await previousSession.close()
            }
            guard generation == self.sessionGeneration else { return }
            await self.prepareSession(url, generation: generation)
        }
        sessionChangeTask = change
        await change.value
    }

    private func prepareSession(_ url: URL?, generation: UInt) async {
        do {
            guard let url,
                  let candidate = try await StreamSessionBuilderFactory.shared.make(url)
                    .setMode(.playback)
                    .build() else {
                throw StreamSessionBuilderFactory.Error.illegalArgument
            }
            await candidate.setMaxRetryCount(0)
            let stream = await candidate.stream
            await stream.attachAudioPlayer(audioPlayer)
            guard generation == sessionGeneration else {
                await candidate.stream.attachAudioPlayer(nil)
                try? await candidate.close()
                return
            }
            session = candidate
            sessionURL = url
            if let view {
                playbackVideoOutput?.bind(to: stream)
                await stream.addOutput(view)
                if generation != sessionGeneration || self.view !== view {
                    await stream.removeOutput(view)
                }
            }
            guard generation == sessionGeneration else { return }
            stateTask = Task { [weak self] in
                for await readyState in await candidate.readyState {
                    guard !Task.isCancelled, let self, generation == self.sessionGeneration else { return }
                    self.readyState = readyState
                    switch readyState {
                    case .open:
                        self.playbackVideoOutput?.bind(to: stream)
                        self.dismissError()
                        UIApplication.shared.isIdleTimerDisabled = false
                    default:
                        if readyState == .closed { self.playbackVideoOutput?.bind(to: nil) }
                        UIApplication.shared.isIdleTimerDisabled = true
                    }
                }
            }
        } catch {
            guard generation == sessionGeneration else { return }
            self.error = error
            hasError = true
            logger.error(error)
        }
    }

    private func attachView(_ view: some StreamOutput) async {
        let previousView = self.view
        playbackVideoOutput?.bind(to: nil)
        let output: any StreamOutput
        if supportsSuperResolution {
            output = PlaybackVideoOutput(renderer: view, isEnabled: superResolutionEnabled) { [weak self] unavailable in
                self?.superResolutionUnavailable = unavailable
            }
        } else {
            output = view
        }
        self.view = output
        let generation = sessionGeneration
        guard let session else { return }
        let stream = await session.stream
        if let previousView { await stream.removeOutput(previousView) }
        guard self.view === output, generation == sessionGeneration else { return }
        playbackVideoOutput?.bind(to: stream)
        await stream.addOutput(output)
        if self.view !== output || generation != sessionGeneration {
            await stream.removeOutput(output)
        }
    }
}

@MainActor
private final class PlaybackVideoOutput: StreamOutput {
    let renderer: any StreamOutput
    var isEnabled: Bool {
        didSet { if isEnabled != oldValue { reset() } }
    }
    private let onFallback: (Bool) -> Void
    private weak var source: (any StreamConvertible)?
    private var converter: Any?
    private var dimensions: CGSize?
    private var pending: Task<Void, Never>?
    private var unavailable = false {
        didSet { if unavailable != oldValue { onFallback(unavailable) } }
    }

    init(renderer: any StreamOutput, isEnabled: Bool, onFallback: @escaping (Bool) -> Void) {
        self.renderer = renderer
        self.isEnabled = isEnabled
        self.onFallback = onFallback
    }

    func bind(to stream: (any StreamConvertible)?) {
        guard source !== stream else { return }
        reset()
        source = stream
    }

    func reset() {
        pending?.cancel()
        pending = nil
        if #available(iOS 26.0, visionOS 26.0, *), let converter = converter as? SuperResolutionSampleBufferConverter {
            Task { await converter.close() }
        }
        converter = nil
        dimensions = nil
        unavailable = false
    }

    nonisolated func stream(_ stream: some StreamConvertible, didOutput audio: AVAudioBuffer, when: AVAudioTime) {}

    nonisolated func stream(_ stream: some StreamConvertible, didOutput video: CMSampleBuffer) {
        Task { @MainActor [weak self] in
            guard let self, source === stream else { return }
            display(video, from: stream)
        }
    }

    private func display(_ video: CMSampleBuffer, from stream: some StreamConvertible) {
        guard isEnabled, #available(iOS 26.0, visionOS 26.0, *), let image = video.imageBuffer else {
            renderer.stream(stream, didOutput: video)
            return
        }
        let width = CVPixelBufferGetWidth(image)
        let height = CVPixelBufferGetHeight(image)
        let size = CGSize(width: width, height: height)
        if dimensions != size {
            reset()
            dimensions = size
        }
        guard !unavailable else {
            renderer.stream(stream, didOutput: video)
            return
        }
        guard let converter = converter as? SuperResolutionSampleBufferConverter else {
            renderer.stream(stream, didOutput: video)
            if pending == nil { prepare(width: width, height: height) }
            return
        }
        // Keep only one enhanced frame in flight so processing cannot grow playback latency.
        guard pending == nil else { return }
        pending = Task { [weak self] in
            do {
                let output = try await converter.convert(video)
                guard !Task.isCancelled, let self else { return }
                pending = nil
                renderer.stream(stream, didOutput: output)
            } catch {
                guard !Task.isCancelled, let self else { return }
                pending = nil
                unavailable = true
                self.converter = nil
                renderer.stream(stream, didOutput: video)
                await converter.close()
            }
        }
    }

    @available(iOS 26.0, visionOS 26.0, *)
    private func prepare(width: Int, height: Int) {
        let converter = SuperResolutionSampleBufferConverter()
        pending = Task { [weak self] in
            do {
                try await converter.prepare(width: width, height: height)
                guard !Task.isCancelled, let self else { await converter.close(); return }
                pending = nil
                self.converter = converter
            } catch {
                guard !Task.isCancelled, let self else { return }
                pending = nil
                unavailable = true
            }
        }
    }
}

#if !os(visionOS)
extension PlaybackViewModel: MTHKViewRepresentable.PreviewSource {
    // MARK: MTHKViewRepresentable.PreviewSource
    nonisolated func connect(to view: MTHKView) {
        Task { @MainActor in
            pictureInPictureController?.stopPictureInPicture()
            pictureInPictureController = nil
            await attachView(view)
        }
    }
}

#endif

extension PlaybackViewModel: PiPHKViewRepresentable.PreviewSource {
    // MARK: PiPHKSwiftUiView.PreviewSource
    nonisolated func connect(to view: HaishinKit.PiPHKView) {
        Task { @MainActor in
            let contentSource = AVPictureInPictureController.ContentSource(sampleBufferDisplayLayer: view.layer, playbackDelegate: playbackDelegate)
            if let pictureInPictureController {
                pictureInPictureController.contentSource = contentSource
            } else {
                pictureInPictureController = AVPictureInPictureController(contentSource: contentSource)
            }
            await attachView(view)
        }
    }
}

final class PlaybackDelegate: NSObject, AVPictureInPictureSampleBufferPlaybackDelegate {
    // MARK: AVPictureInPictureControllerDelegate
    func pictureInPictureController(_ pictureInPictureController: AVPictureInPictureController, setPlaying playing: Bool) {
    }

    func pictureInPictureControllerTimeRangeForPlayback(_ pictureInPictureController: AVPictureInPictureController) -> CMTimeRange {
        return CMTimeRange(start: .zero, duration: .positiveInfinity)
    }

    func pictureInPictureControllerIsPlaybackPaused(_ pictureInPictureController: AVPictureInPictureController) -> Bool {
        return false
    }

    func pictureInPictureController(_ pictureInPictureController: AVPictureInPictureController, didTransitionToRenderSize newRenderSize: CMVideoDimensions) {
    }

    func pictureInPictureController(_ pictureInPictureController: AVPictureInPictureController, skipByInterval skipInterval: CMTime, completion completionHandler: @escaping () -> Void) {
        completionHandler()
    }
}
