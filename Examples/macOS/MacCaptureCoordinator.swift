import AVFoundation
import HaishinKit

/// Serializes device ownership across windows and the publisher lifecycle-test sheet.
actor MacCaptureCoordinator {
    static let shared = MacCaptureCoordinator()
    private var microphoneCaptures: [UInt8: MacMicrophoneCapture] = [:]
    private var activeMixer: MediaMixer?
    private var tail: Task<Void, Never>?
    private var videoIDs: [UInt8: String] = [:]
    private var audioIDs: [UInt8: String] = [:]
    private var audioEngineMode: Bool?

    func configuredAudioTracks(_ mixer: MediaMixer) -> Set<UInt8> {
        activeMixer === mixer ? Set(audioIDs.keys) : []
    }

    func activate(_ mixer: MediaMixer, frameRate: Double, useAudioEngine: Bool, microphoneEnabled: Bool, videoDeviceID: String = "", audioDeviceID: String = "", additionalVideos: [MacCaptureDevices.Input] = [], additionalAudios: [MacCaptureDevices.Input] = []) async -> String? {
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
            return await configure(mixer, frameRate: frameRate, useAudioEngine: useAudioEngine, microphoneEnabled: microphoneEnabled, videoDeviceID: videoDeviceID, audioDeviceID: audioDeviceID, configureVideo: true, additionalVideos: additionalVideos, additionalAudios: additionalAudios)
        }
        tail = Task { _ = await operation.value }
        return await operation.value
    }

    func updateInputs(_ mixer: MediaMixer, frameRate: Double, useAudioEngine: Bool, microphoneEnabled: Bool,
                      videoDeviceID: String, audioDeviceID: String, configureVideo: Bool, additionalVideos: [MacCaptureDevices.Input] = [], additionalAudios: [MacCaptureDevices.Input] = []) async -> String? {
        let previous = tail
        let operation = Task { () -> String? in
            await previous?.value
            guard activeMixer === mixer else { return nil }
            return await configure(mixer, frameRate: frameRate, useAudioEngine: useAudioEngine, microphoneEnabled: microphoneEnabled,
                                   videoDeviceID: videoDeviceID, audioDeviceID: audioDeviceID, configureVideo: configureVideo, additionalVideos: additionalVideos, additionalAudios: additionalAudios)
        }
        tail = Task { _ = await operation.value }
        return await operation.value
    }

    private func configure(_ mixer: MediaMixer, frameRate: Double, useAudioEngine: Bool, microphoneEnabled: Bool,
                           videoDeviceID: String, audioDeviceID: String, configureVideo: Bool,
                           additionalVideos: [MacCaptureDevices.Input], additionalAudios: [MacCaptureDevices.Input]) async -> String? {
        var issues: [String] = []
        let videoInputs = [MacCaptureDevices.Input(id: 0, deviceID: videoDeviceID)] + additionalVideos
        let audioInputs = [MacCaptureDevices.Input(id: 0, deviceID: microphoneEnabled ? audioDeviceID : MacCaptureDevices.none)] + additionalAudios
        do {
            let requested = Set(videoInputs.map(\.id))
            for track in videoIDs.keys.filter({ !requested.contains($0) }) {
                try? await mixer.attachVideo(nil, track: track)
                videoIDs[track] = nil
                if let blank = ScreenCaptureSource.blackFrame() { await mixer.append(blank, track: track) }
            }
            var used = Set<String>()
            for input in videoInputs.sorted(by: { $0.id < $1.id }) {
                if !configureVideo && input.id == 0 { continue }
                var device = AVCaptureDevice.authorizationStatus(for: .video) == .authorized ? MacCaptureDevices.resolve(input.deviceID, type: .video) : nil
                if let selected = device, !used.insert(selected.uniqueID).inserted { device = nil; issues.append(String(localized: "A device can only be assigned to one input track.")) }
                if device == nil && input.deviceID != MacCaptureDevices.none { issues.append(String(localized: "Selected camera is unavailable or access is not granted.")) }
                if videoIDs[input.id] != device?.uniqueID {
                    let hadVideo = videoIDs[input.id] != nil
                    videoIDs[input.id] = nil
                    do { try await mixer.attachVideo(device, track: input.id); videoIDs[input.id] = device?.uniqueID }
                    catch { issues.append(String(localized: "Camera: \(error.localizedDescription)")) }
                    if hadVideo, let blank = ScreenCaptureSource.blackFrame() { await mixer.append(blank, track: input.id) }
                }
                try? await mixer.configuration(video: input.id) { try $0.setFrameRate(frameRate) }
            }
        }
        let requested = Set(audioInputs.map(\.id))
        for track in Set(audioIDs.keys).union(microphoneCaptures.keys).filter({ !requested.contains($0) || audioEngineMode != useAudioEngine }) {
            microphoneCaptures.removeValue(forKey: track)?.stop()
            try? await mixer.attachAudio(nil, track: track)
            audioIDs[track] = nil
        }
        audioEngineMode = useAudioEngine
        var used = Set<String>()
        for input in audioInputs.sorted(by: { $0.id < $1.id }) {
            var device = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized ? MacCaptureDevices.resolve(input.deviceID, type: .audio) : nil
            if let selected = device, !used.insert(selected.uniqueID).inserted { device = nil; issues.append(String(localized: "A device can only be assigned to one input track.")) }
            if device == nil && input.deviceID != MacCaptureDevices.none { issues.append(String(localized: "Selected audio input is unavailable or access is not granted.")) }
            if audioIDs[input.id] != device?.uniqueID {
                microphoneCaptures.removeValue(forKey: input.id)?.stop()
                audioIDs[input.id] = nil
                do {
                    try await mixer.attachAudio(useAudioEngine ? nil : device, track: input.id)
                    if useAudioEngine, let device {
                        let capture = MacMicrophoneCapture(mixer: mixer, track: input.id)
                        try capture.start(deviceUID: input.deviceID.isEmpty ? nil : device.uniqueID)
                        microphoneCaptures[input.id] = capture
                    }
                    audioIDs[input.id] = device?.uniqueID
                } catch { issues.append(String(localized: "Audio input: \(error.localizedDescription)")) }
            }
        }
        var audioSettings = await mixer.audioMixerSettings
        audioSettings.mainTrack = audioIDs.keys.min() ?? 0
        await mixer.setAudioMixerSettings(audioSettings)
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
        microphoneCaptures.values.forEach { $0.stop() }; microphoneCaptures.removeAll()
        for track in audioIDs.keys { try? await mixer.attachAudio(nil, track: track) }
        for track in videoIDs.keys { try? await mixer.attachVideo(nil, track: track) }
        videoIDs.removeAll(); audioIDs.removeAll(); audioEngineMode = nil
        await mixer.stopRunning()
        try? await mixer.attachAudio(nil)
        try? await mixer.attachVideo(nil)
    }
}
