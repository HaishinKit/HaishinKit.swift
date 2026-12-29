@preconcurrency import AVFoundation
import Foundation

final actor AudioPlayerNode {
    static let bufferCounts: Int = 10

    var currentTime: TimeInterval? {
        if playerNode.isPlaying {
            guard
                let nodeTime = playerNode.lastRenderTime,
                nodeTime.isSampleTimeValid || nodeTime.isHostTimeValid,
                let playerTime = playerNode.playerTime(forNodeTime: nodeTime) else {
                return nil
            }
            return TimeInterval(playerTime.sampleTime) / playerTime.sampleRate
        }
        return nil
    }
    private(set) var isPaused = false
    private(set) var isRunning = false
    private(set) var soundTransfrom = SoundTransform()
    private let playerNode: AVAudioPlayerNode
    private var bufferTime: TimeInterval = 0
    private var audioTime = AudioTime()
    private var scheduledAudioBuffers: Int = 0
    private var scheduledAudioDuration: TimeInterval = 0
    private var playbackGeneration: UInt = 0
    private weak var player: AudioPlayer?
    private var format: AVAudioFormat?

    init(player: AudioPlayer, playerNode: AVAudioPlayerNode) {
        self.player = player
        self.playerNode = playerNode
    }

    func setBufferTime(_ seconds: TimeInterval) {
        bufferTime = seconds
    }

    func setSoundTransfrom(_ soundTransfrom: SoundTransform) {
        soundTransfrom.apply(playerNode)
    }

    func enqueue(_ audioBuffer: AVAudioBuffer, when: AVAudioTime) async {
        // A stream's queued stop/start can arrive out of order. Keep accepting new PCM;
        // the generation checks below discard scheduling work from the previous playback.
        let generation = playbackGeneration
        guard !Task.isCancelled, let audioBuffer = audioBuffer as? AVAudioPCMBuffer, let player else {
            return
        }
        let inputFormat = audioBuffer.format
        if format != inputFormat {
            format = inputFormat
            await player.connect(self, format: inputFormat)
        }
        guard await player.isConnected(self), !Task.isCancelled,
              generation == playbackGeneration, format == inputFormat else {
            return
        }
        if !audioTime.hasAnchor {
            // Scheduled sample times belong to the player, not the engine's render clock.
            audioTime.anchor(AVAudioTime(sampleTime: 0, atRate: audioBuffer.format.sampleRate))
        }
        let scheduledTime = audioTime.at
        audioTime.advanced(Int64(audioBuffer.frameLength))
        let bufferDuration = Double(audioBuffer.frameLength) / audioBuffer.format.sampleRate
        scheduledAudioBuffers += 1
        scheduledAudioDuration += bufferDuration
        // Submit the PCM before returning to the caller or starting the render clock.
        playerNode.scheduleBuffer(audioBuffer, at: scheduledTime, options: []) { [weak self] in
            Task {
                await self?.didConsumeBuffer(duration: bufferDuration, generation: generation)
            }
        }
        let ready = bufferTime > 0 ? scheduledAudioDuration >= bufferTime : Self.bufferCounts <= scheduledAudioBuffers
        if !isPaused && !playerNode.isPlaying && ready {
            playerNode.play()
        }
    }

    private func didConsumeBuffer(duration: TimeInterval, generation: UInt) {
        guard generation == playbackGeneration else {
            return
        }
        scheduledAudioBuffers -= 1
        scheduledAudioDuration = max(0, scheduledAudioDuration - duration)
    }

    func detach() async {
        await stopRunning()
        await player?.detach(self)
    }
}

extension AudioPlayerNode: AsyncRunner {
    // MARK: AsyncRunner
    func startRunning() {
        guard !isRunning else {
            return
        }
        scheduledAudioBuffers = 0
        scheduledAudioDuration = 0
        playbackGeneration &+= 1
        isRunning = true
    }

    func stopRunning() async {
        guard isRunning else {
            return
        }
        isRunning = false
        playbackGeneration &+= 1
        scheduledAudioBuffers = 0
        scheduledAudioDuration = 0
        playerNode.stop()
        playerNode.reset()
        audioTime.reset()
        if format != nil {
            format = nil
            await player?.connect(self, format: nil)
        }
    }
}

extension AudioPlayerNode: Hashable {
    // MARK: Hashable
    nonisolated public static func == (lhs: AudioPlayerNode, rhs: AudioPlayerNode) -> Bool {
        lhs === rhs
    }

    nonisolated public func hash(into hasher: inout Hasher) {
        hasher.combine(ObjectIdentifier(self))
    }
}
