import AVFoundation
import HaishinKit
@preconcurrency import Logboard
import ReplayKit
import RTCHaishinKit
import RTMPHaishinKit
import SRTHaishinKit
import VideoToolbox

nonisolated let logger = LBLogger.with("com.haishinkit.Screencast")

final class SampleHandler: RPBroadcastSampleHandler, @unchecked Sendable {
    private let mixer = MediaMixer(captureSessionMode: .manual, multiTrackAudioMixingEnabled: true)
    private var volumeObserver: NSKeyValueObservation?
    // ReplayKit serializes sample callbacks. Session setup can finish before or after the first frame.
    private var needsVideoSize = true
    @MainActor private var session: StreamSession?
    @MainActor private var pendingVideoSize: CGSize?

    override func broadcastStarted(withSetupInfo setupInfo: [String: NSObject]?) {
        LBLogger.with(kHaishinKitIdentifier).level = .trace
        LBLogger.with(kRTMPHaishinKitIdentifier).level = .trace
        LBLogger.with(kSRTHaishinKitIdentifier).level = .trace
        LBLogger.with(kRTCHaishinKitIdentifier).level = .trace
        // ReplayKit supplies app audio even when the device is muted.
        volumeObserver = AVAudioSession.sharedInstance().observe(\.outputVolume, options: []) { [mixer] _, _ in
            Task { await SampleHandler.updateAppVolume(on: mixer) }
        }
        Task { @MainActor in
            await StreamSessionBuilderFactory.shared.register(RTMPSessionFactory())
            await StreamSessionBuilderFactory.shared.register(SRTSessionFactory())
            await StreamSessionBuilderFactory.shared.register(HTTPSessionFactory())
            await SRTLogger.shared.setLevel(.debug)
            await RTCLogger.shared.setLevel(.info)

            do {
                guard let session = try await StreamSessionBuilderFactory.shared.make(Preference.default.makeURL()).build() else { return }
                self.session = session
                await configureVideoIfReady()
                // Limit the number of waiting mixer images in the broadcast extension.
                var videoSetting = await mixer.videoMixerSettings
                videoSetting.mode = .passthrough
                await session.stream.setVideoInputBufferCounts(5)
                await mixer.setVideoMixerSettings(videoSetting)
                await mixer.addOutput(session.stream)
                await Self.updateAppVolume(on: mixer)
                await mixer.startRunning()
                try await session.connect {}
            } catch {
                logger.error(error)
            }
        }
    }

    private static func updateAppVolume(on mixer: isolated MediaMixer) {
        // Notification tasks can run out of order. Read and apply the current volume in one mixer turn.
        var settings = mixer.audioMixerSettings
        settings.tracks[1, default: .default].volume = AVAudioSession.sharedInstance().outputVolume * 0.5
        mixer.setAudioMixerSettings(settings)
    }

    @MainActor
    private func configureVideoIfReady() async {
        guard let session, let size = pendingVideoSize else { return }
        pendingVideoSize = nil
        var settings = await session.stream.videoSettings
        settings.videoSize = size
        settings.profileLevel = kVTProfileLevel_H264_Baseline_AutoLevel as String
        try? await session.stream.setVideoSettings(settings)
    }

    override func processSampleBuffer(_ sampleBuffer: CMSampleBuffer, with sampleBufferType: RPSampleBufferType) {
        guard sampleBuffer.dataReadiness == .ready else { return }
        switch sampleBufferType {
        case .video:
            // ReplayKit owns the sample until return. The shallow copy retains the same pixel buffer.
            guard let video = try? CMSampleBuffer(copying: sampleBuffer) else { return }
            if needsVideoSize, let dimensions = video.formatDescription?.dimensions {
                needsVideoSize = false
                let size = CGSize(width: CGFloat(dimensions.width), height: CGFloat(dimensions.height))
                Task { @MainActor in
                    pendingVideoSize = size
                    await configureVideoIfReady()
                }
            }
            mixer.append(video)
        case .audioMic:
            mixer.append(sampleBuffer, track: 0)
        case .audioApp:
            mixer.append(sampleBuffer, track: 1)
        @unknown default:
            break
        }
    }
}
