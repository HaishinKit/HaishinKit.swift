@preconcurrency import AVFoundation
import Foundation

/// An actor that provides a stream playback feature.
package final actor IncomingStream {
    public private(set) var isRunning = false
    /// The sound transform value control.
    public var soundTransfrom: SoundTransform? {
        get async {
            return await audioPlayerNode?.soundTransfrom
        }
    }
    private lazy var mediaLink = MediaLink()
    private lazy var audioCodec = AudioCodec()
    private lazy var videoCodec = VideoCodec()
    private var delivery: CodecDelivery?
    private var playback: Task<Void, Never>?
    private var playbackTransition: Task<Void, Never>?
    private weak var stream: (any _Stream)?
    private(set) var audioPlayerNode: AudioPlayerNode?
    private var bufferTime: TimeInterval = 0

    /// Creates a new instance.
    package init(_ stream: some _Stream) {
        self.stream = stream
    }

    /// Sets the sound transform value control.
    public func setSoundTransform(_ soundTransfrom: SoundTransform) async {
        await audioPlayerNode?.setSoundTransfrom(soundTransfrom)
    }

    /// Appends a sample buffer for playback.
    public func append(_ buffer: CMSampleBuffer) {
        switch buffer.formatDescription?.mediaType {
        case .audio:
            audioCodec.append(buffer)
        case .video:
            videoCodec.append(buffer)
        default:
            break
        }
    }

    /// Appends an audio buffer for playback.
    public func append(_ buffer: AVAudioBuffer, when: AVAudioTime) {
        audioCodec.append(buffer, when: when)
    }

    /// Starts playback with a configuration captured by the requesting stream.
    package func startRunning(bufferTime: TimeInterval) async {
        if !isRunning { self.bufferTime = bufferTime }
        await startRunning()
    }

    /// Attaches an audio player.
    public func attachAudioPlayer(_ audioPlayer: AudioPlayer?) async {
        await audioPlayerNode?.detach()
        audioPlayerNode = await audioPlayer?.makePlayerNode()
        await audioPlayerNode?.setBufferTime(bufferTime)
        if isRunning { await audioPlayerNode?.startRunning() }
        await mediaLink.setAudioPlayer(audioPlayerNode)
    }
}

extension IncomingStream: AsyncRunner {
    // MARK: AsyncRunner
    public func startRunning() async {
        guard !isRunning else {
            await playbackTransition?.value
            return
        }
        isRunning = true
        let delivery = CodecDelivery()
        self.delivery = delivery
        // A new run must wait for both the display clock and player node to reset.
        playbackTransition = Task { [playbackTransition] in
            await playbackTransition?.value
            guard self.delivery === delivery else { return }
            await startPlayback(delivery)
        }
        await playbackTransition?.value
    }

    private func startPlayback(_ delivery: CodecDelivery) async {
        delivery.queue.start { [weak self] sample in
            await self?.didDecode(sample)
        }
        audioCodec.settings.format = .pcm
        audioCodec.delegate = delivery
        videoCodec.delegate = delivery
        audioCodec.startRunning()
        videoCodec.startRunning()
        await mediaLink.setBufferTime(bufferTime)
        guard self.delivery === delivery else { return }
        await audioPlayerNode?.setBufferTime(bufferTime)
        guard self.delivery === delivery else { return }
        let frames = await mediaLink.dequeue
        guard self.delivery === delivery else { return }
        playback = Task { [weak stream] in
            for await frame in frames {
                guard !Task.isCancelled else { break }
                await stream?.didReceive(frame)
            }
        }
        await mediaLink.startRunning()
        guard self.delivery === delivery else { return }
        await audioPlayerNode?.startRunning()
    }

    private func didDecode(_ sample: StreamSample) async {
        guard isRunning, !Task.isCancelled else { return }
        switch sample {
        case .video(let video):
            await mediaLink.enqueue(video)
        case .audio(let audio, let when):
            await audioPlayerNode?.enqueue(audio, when: when)
            guard !Task.isCancelled else { return }
            await stream?.didReceive(audio, when: when)
        }
    }

    public func stopRunning() async {
        guard isRunning else {
            await playbackTransition?.value
            return
        }
        isRunning = false
        delivery?.queue.cancel()
        delivery = nil
        playback?.cancel()
        playback = nil
        videoCodec.stopRunning()
        audioCodec.stopRunning()
        videoCodec.delegate = nil
        audioCodec.delegate = nil
        playbackTransition = Task { [playbackTransition, mediaLink, audioPlayerNode] in
            await playbackTransition?.value
            await mediaLink.stopRunning()
            await audioPlayerNode?.stopRunning()
        }
        await playbackTransition?.value
    }
}
