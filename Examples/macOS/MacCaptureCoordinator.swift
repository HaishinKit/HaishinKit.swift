import AVFoundation
import HaishinKit

/// Serializes device ownership across windows and the publisher lifecycle-test sheet.
actor MacCaptureCoordinator {
    static let shared = MacCaptureCoordinator()
    private var microphoneCapture: MacMicrophoneCapture?
    private var activeMixer: MediaMixer?
    private var tail: Task<Void, Never>?
    private var videoID: String?
    private var audioID: String?
    private var audioEngineMode: Bool?

    func activate(_ mixer: MediaMixer, frameRate: Double, useAudioEngine: Bool, microphoneEnabled: Bool, videoDeviceID: String = "", audioDeviceID: String = "") async -> String? {
        let previous = tail
        let operation = Task { () -> String? in
            await previous?.value
            if let activeMixer, activeMixer !== mixer {
                await release(activeMixer)
            }
            activeMixer = mixer
            var settings = await mixer.videoMixerSettings
            settings.mode = .offscreen
            await mixer.setVideoMixerSettings(settings)
            return await configure(mixer, frameRate: frameRate, useAudioEngine: useAudioEngine, microphoneEnabled: microphoneEnabled, videoDeviceID: videoDeviceID, audioDeviceID: audioDeviceID, configureVideo: true)
        }
        tail = Task { _ = await operation.value }
        return await operation.value
    }

    func updateInputs(_ mixer: MediaMixer, frameRate: Double, useAudioEngine: Bool, microphoneEnabled: Bool,
                      videoDeviceID: String, audioDeviceID: String, configureVideo: Bool) async -> String? {
        let previous = tail
        let operation = Task { () -> String? in
            await previous?.value
            guard activeMixer === mixer else { return nil }
            return await configure(mixer, frameRate: frameRate, useAudioEngine: useAudioEngine, microphoneEnabled: microphoneEnabled,
                                   videoDeviceID: videoDeviceID, audioDeviceID: audioDeviceID, configureVideo: configureVideo)
        }
        tail = Task { _ = await operation.value }
        return await operation.value
    }

    private func configure(_ mixer: MediaMixer, frameRate: Double, useAudioEngine: Bool, microphoneEnabled: Bool,
                           videoDeviceID: String, audioDeviceID: String, configureVideo: Bool) async -> String? {
        var issues: [String] = []
        if configureVideo {
            let camera = AVCaptureDevice.authorizationStatus(for: .video) == .authorized ? MacCaptureDevices.resolve(videoDeviceID, type: .video) : nil
            if camera == nil && videoDeviceID != MacCaptureDevices.none {
                issues.append(String(localized: "Selected camera is unavailable or access is not granted."))
            }
            if videoID != camera?.uniqueID {
                do { try await mixer.attachVideo(camera, track: 0); videoID = camera?.uniqueID }
                catch { issues.append(String(localized: "Camera: \(error.localizedDescription)")) }
            }
        }
        let microphone = microphoneEnabled && AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
            ? MacCaptureDevices.resolve(audioDeviceID, type: .audio) : nil
        if microphoneEnabled && microphone == nil { issues.append(String(localized: "Selected audio input is unavailable or access is not granted.")) }
        if audioID != microphone?.uniqueID || audioEngineMode != useAudioEngine {
            microphoneCapture?.stop()
            microphoneCapture = nil
            audioID = nil
            audioEngineMode = nil
            do {
                try await mixer.attachAudio(useAudioEngine ? nil : microphone, track: 0)
                if useAudioEngine, let microphone {
                    let capture = MacMicrophoneCapture(mixer: mixer)
                    try capture.start(deviceUID: audioDeviceID.isEmpty ? nil : microphone.uniqueID)
                    microphoneCapture = capture
                }
                audioID = microphone?.uniqueID
                audioEngineMode = useAudioEngine
            } catch { issues.append(String(localized: "Audio input: \(error.localizedDescription)")) }
        }
        if configureVideo { try? await mixer.configuration(video: 0) { try $0.setFrameRate(frameRate) } }
        await mixer.startRunning()
        return issues.isEmpty ? nil : issues.joined(separator: "\n")
    }

    func deactivate(_ mixer: MediaMixer) async {
        let previous = tail
        let operation = Task {
            await previous?.value
            guard activeMixer === mixer else { return }
            await release(mixer)
            activeMixer = nil
        }
        tail = operation
        await operation.value
    }

    private func release(_ mixer: MediaMixer) async {
        await mixer.setMonitoringEnabled(false)
        microphoneCapture?.stop()
        microphoneCapture = nil
        videoID = nil; audioID = nil; audioEngineMode = nil
        await mixer.stopRunning()
        try? await mixer.attachAudio(nil)
        try? await mixer.attachVideo(nil)
    }
}
