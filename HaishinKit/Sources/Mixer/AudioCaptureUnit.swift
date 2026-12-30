import AVFoundation

final class AudioCaptureUnit: CaptureUnit {
    var lockQueue: DispatchQueue { input.queue }
    private(set) var isSuspended = false

    #if os(tvOS)
    private var _devices: [UInt8: Any] = [:]
    @available(tvOS 17.0, *)
    var devices: [UInt8: AudioDeviceUnit] {
        set {
            _devices = newValue
        }
        get {
            _devices as! [UInt8: AudioDeviceUnit]
        }
    }
    #else
    var devices: [UInt8: AudioDeviceUnit] = [:]
    #endif

    private let session: (any CaptureSessionConvertible)
    let input: AudioMixerInput

    init(_ session: some CaptureSessionConvertible, isMultiTrackAudioMixingEnabled: Bool) {
        self.session = session
        input = AudioMixerInput(multiTrack: isMultiTrackAudioMixingEnabled)
    }

    #if os(iOS) || os(macOS) || os(tvOS)
    @available(tvOS 17.0, *)
    func attachAudio(_ track: UInt8, device: AVCaptureDevice?, configuration: AudioDeviceConfigurationBlock?) throws {
        try session.configuration { _ in
            session.detachCapture(devices[track])
            devices[track] = nil
            if let device {
                let capture = try AudioDeviceUnit(track, device: device)
                capture.setSampleBufferDelegate(self)
                try? configuration?(capture)
                session.attachCapture(capture)
                devices[track] = capture
            }
        }
    }

    @available(tvOS 17.0, *)
    func makeDataOutput(_ track: UInt8) -> AudioDeviceUnitDataOutput {
        return .init(track: track, input: input)
    }
    #endif

    @available(tvOS 17.0, *)
    func suspend() {
        guard !isSuspended else {
            return
        }
        for capture in devices.values {
            session.detachCapture(capture)
        }
        isSuspended = true
    }

    @available(tvOS 17.0, *)
    func resume() {
        guard isSuspended else {
            return
        }
        for capture in devices.values {
            session.attachCapture(capture)
        }
        isSuspended = false
    }

    func finish() {
        input.finish()
    }
}
