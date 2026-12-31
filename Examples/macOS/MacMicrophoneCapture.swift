@preconcurrency import AVFoundation
import HaishinKit
import AudioToolbox
import CoreAudio

/// AVAudioEngine input avoids putting the microphone in the camera's AVCaptureSession.
final class MacMicrophoneCapture {
    private let engine = AVAudioEngine()
    private let mixer: MediaMixer
    private let track: UInt8
    private var hasTap = false
    private var consumer: Task<Void, Never>?

    init(mixer: MediaMixer, track: UInt8 = 0) {
        self.mixer = mixer
        self.track = track
    }

    func start(deviceUID: String? = nil) throws {
        let input = engine.inputNode
        if let deviceUID {
            guard let unit = input.audioUnit, var device = Self.audioDeviceID(for: deviceUID) else {
                throw NSError(domain: "HaishinKit.Capture", code: -1, userInfo: [NSLocalizedDescriptionKey: String(localized: "The selected audio input is unavailable. Try AVCaptureSession in Settings → Capture.")])
            }
            let status = AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0,
                                              &device, UInt32(MemoryLayout<AudioDeviceID>.size))
            guard status == noErr else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
        }
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { throw CocoaError(.fileReadUnknown) }
        let buffers = AsyncStream<(AVAudioPCMBuffer, AVAudioTime)>.makeStream(bufferingPolicy: .bufferingNewest(4))
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, time in
            // The tap can reuse its buffer after returning; retain an independent copy.
            guard let copy = AVAudioPCMBuffer(pcmFormat: buffer.format, frameCapacity: buffer.frameLength) else { return }
            copy.frameLength = buffer.frameLength
            let source = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: buffer.audioBufferList))
            let destination = UnsafeMutableAudioBufferListPointer(copy.mutableAudioBufferList)
            for index in source.indices {
                if let from = source[index].mData, let to = destination[index].mData {
                    memcpy(to, from, Int(source[index].mDataByteSize))
                }
            }
            buffers.continuation.yield((copy, time))
        }
        hasTap = true
        consumer = Task.detached { [mixer, track] in
            for await (buffer, time) in buffers.stream {
                guard !Task.isCancelled else { break }
                mixer.append(buffer, when: time, track: track)
            }
        }
        do {
            engine.prepare()
            try engine.start()
        } catch {
            stop()
            throw error
        }
    }

    // Select this engine's input device; never change the system's default input.
    private static func audioDeviceID(for uid: String) -> AudioDeviceID? {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size) == noErr else { return nil }
        guard size >= MemoryLayout<AudioDeviceID>.size else { return nil }
        var devices = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        let status = devices.withUnsafeMutableBytes { AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, $0.baseAddress!) }
        guard status == noErr else { return nil }
        for device in devices {
            var property = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyDeviceUID, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
            var value: Unmanaged<CFString>?; var bytes = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
            guard AudioObjectGetPropertyData(device, &property, 0, nil, &bytes, &value) == noErr else { continue }
            if let value, value.takeRetainedValue() as String == uid { return device }
        }
        return nil
    }

    func stop() {
        engine.stop()
        if hasTap { engine.inputNode.removeTap(onBus: 0); hasTap = false }
        consumer?.cancel()
        consumer = nil
    }
}
