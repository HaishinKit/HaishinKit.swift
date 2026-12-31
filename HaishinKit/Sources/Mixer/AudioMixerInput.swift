import AVFoundation

/// Capture callbacks already run on this queue. Manual input, configuration,
/// and lifecycle changes synchronously join it before touching the mixer.
final class AudioMixerInput: @unchecked Sendable {
    typealias Frame = (buffer: AVAudioPCMBuffer, when: AVAudioTime)

    let queue = DispatchQueue(label: "com.haishinkit.HaishinKit.AudioCaptureUnit.lock")
    private let queueKey = DispatchSpecificKey<Void>()

    var settings: AudioMixerSettings {
        get { queue.sync { mixer.settings } }
        set { queue.sync { mixer.settings = newValue } }
    }

    var inputFormats: [UInt8: AVAudioFormat] {
        queue.sync { mixer.inputFormats }
    }

    var isMonitoringEnabled: Bool {
        get { queue.sync { monitor.isRunning } }
        set {
            queue.sync {
                if newValue {
                    monitor.startRunning()
                } else {
                    monitor.stopRunning()
                }
            }
        }
    }

    private let multiTrack: Bool
    private let monitor = AudioMonitor()
    private var mixer: any AudioMixer
    private var output: MediaQueue<Frame>?

    init(multiTrack: Bool) {
        self.multiTrack = multiTrack
        mixer = multiTrack ? AudioMixerByMultiTrack() : AudioMixerBySingleTrack()
        mixer.delegate = self
        queue.setSpecific(key: queueKey, value: ())
    }

    func start(_ configure: (MediaQueue<Frame>) -> Void) {
        queue.sync {
            guard output == nil else { return }
            let output = MediaQueue<Frame>()
            configure(output)
            self.output = output
        }
    }

    func finish() {
        queue.sync {
            output?.cancel()
            output = nil
            monitor.inputFormat = nil
            // Discard partial packets and clock anchors, keeping the user's settings.
            let settings = mixer.settings
            mixer = multiTrack ? AudioMixerByMultiTrack() : AudioMixerBySingleTrack()
            mixer.settings = settings
            mixer.delegate = self
        }
    }

    func append(_ track: UInt8, buffer: AVAudioPCMBuffer, when: AVAudioTime) {
        onCaptureQueue {
            guard output != nil else { return }
            mixer.append(track, buffer: buffer, when: when)
        }
    }

    func append(_ track: UInt8, buffer: CMSampleBuffer) {
        onCaptureQueue { capture(track, buffer: buffer) }
    }

    private func onCaptureQueue(_ body: () -> Void) {
        if DispatchQueue.getSpecific(key: queueKey) != nil {
            body()
        } else {
            queue.sync(execute: body)
        }
    }

    func capture(_ track: UInt8, buffer: CMSampleBuffer) {
        dispatchPrecondition(condition: .onQueue(queue))
        guard output != nil, buffer.isValid, buffer.formatDescription?.mediaSubType == .linearPCM,
              buffer.dataReadiness == .ready, buffer.presentationTimeStamp.isNumeric else { return }
        mixer.append(track, buffer: buffer)
    }
}

extension AudioMixerInput: AudioMixerDelegate {
    func audioMixer(_ audioMixer: some AudioMixer, track: UInt8, didInput buffer: AVAudioPCMBuffer, when: AVAudioTime) {
    }

    func audioMixer(_ audioMixer: some AudioMixer, errorOccurred error: AudioMixerError) {
        logger.warn(error)
    }

    func audioMixer(_ audioMixer: some AudioMixer, didOutput audioFormat: AVAudioFormat) {
        if monitor.isRunning, monitor.inputFormat != audioFormat {
            monitor.inputFormat = audioFormat
        }
    }

    func audioMixer(_ audioMixer: some AudioMixer, didOutput audioBuffer: AVAudioPCMBuffer, when: AVAudioTime) {
        // Converters and mixer nodes reuse their buffer as soon as this callback returns.
        if let copy = audioBuffer.clone() {
            output?.append((copy, when))
        }
        monitor.append(audioBuffer, when: when)
    }
}
