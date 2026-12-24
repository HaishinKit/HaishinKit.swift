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
        func resolve(_ inputs: [MacCaptureDevices.Input], type: AVMediaType) -> [UInt8: AVCaptureDevice] {
            var devices: [UInt8: AVCaptureDevice] = [:]
            var used = Set<String>()
            for input in inputs.sorted(by: { $0.id < $1.id }) where input.deviceID != MacCaptureDevices.none {
                guard AVCaptureDevice.authorizationStatus(for: type) == .authorized,
                      let device = MacCaptureDevices.resolve(input.deviceID, type: type) else {
                    issues.append(type == .video ? String(localized: "Selected camera is unavailable or access is not granted.") : String(localized: "Selected audio input is unavailable or access is not granted."))
                    continue
                }
                guard used.insert(device.uniqueID).inserted else {
                    issues.append(String(localized: "A device can only be assigned to one input track."))
                    continue
                }
                devices[input.id] = device
            }
            return devices
        }
        let videos = resolve(videoInputs, type: .video)
        let audios = resolve(audioInputs, type: .audio)
        // Release displaced owners before any new attachment. AVFoundation can reject a
        // second input for the same device without attachVideo/attachAudio throwing.
        for track in videoIDs.keys.filter({ (configureVideo || $0 != 0) && videoIDs[$0] != videos[$0]?.uniqueID }) {
            try? await mixer.attachVideo(nil, track: track)
            videoIDs[track] = nil
            if let blank = ScreenCaptureSource.blackFrame() { await mixer.append(blank, track: track) }
        }
        for track in Set(audioIDs.keys).union(microphoneCaptures.keys).filter({ audioEngineMode != useAudioEngine || audioIDs[$0] != audios[$0]?.uniqueID }) {
            microphoneCaptures.removeValue(forKey: track)?.stop()
            try? await mixer.attachAudio(nil, track: track)
            audioIDs[track] = nil
        }
        audioEngineMode = useAudioEngine
        for track in videos.keys.sorted() where configureVideo || track != 0 {
            guard let device = videos[track] else { continue }
            if videoIDs[track] != device.uniqueID {
                do {
                    try await mixer.attachVideo(device, track: track)
                    try await mixer.configuration(video: track) { unit in
                        guard let connection = unit.connection, let output = unit.output,
                              output.connections.contains(where: { $0 === connection }) else {
                            throw NSError(domain: "HaishinKit.Capture", code: -1, userInfo: [NSLocalizedDescriptionKey: String(localized: "The selected video input could not be connected.")])
                        }
                    }
                    videoIDs[track] = device.uniqueID
                } catch {
                    try? await mixer.attachVideo(nil, track: track)
                    issues.append(String(localized: "Camera: \(error.localizedDescription)"))
                }
            }
            try? await mixer.configuration(video: track) { try $0.setFrameRate(frameRate) }
        }
        for track in audios.keys.sorted() {
            guard let device = audios[track] else { continue }
            if audioIDs[track] != device.uniqueID {
                do {
                    try await mixer.attachAudio(useAudioEngine ? nil : device, track: track)
                    if useAudioEngine {
                        let capture = MacMicrophoneCapture(mixer: mixer, track: track)
                        let input = audioInputs.first { $0.id == track }
                        try capture.start(deviceUID: input?.deviceID.isEmpty == true ? nil : device.uniqueID)
                        microphoneCaptures[track] = capture
                    } else {
                        try await mixer.configuration(audio: track) { unit in
                            guard let connection = unit.connection, let output = unit.output,
                                  output.connections.contains(where: { $0 === connection }) else {
                                throw NSError(domain: "HaishinKit.Capture", code: -1, userInfo: [NSLocalizedDescriptionKey: String(localized: "The selected audio input could not be connected.")])
                            }
                        }
                    }
                    audioIDs[track] = device.uniqueID
                } catch {
                    microphoneCaptures.removeValue(forKey: track)?.stop()
                    try? await mixer.attachAudio(nil, track: track)
                    issues.append(String(localized: "Audio input: \(error.localizedDescription)"))
                }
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
